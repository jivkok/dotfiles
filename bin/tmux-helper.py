#!/usr/bin/env python3
"""tmux / psmux helper: status-bar segments and session save/restore.

Usage:
  tmux-helper.py status-ip {external|local|vpn|all}
  tmux-helper.py status-cpu {cpu|ram|all}
  tmux-helper.py status-docker
  tmux-helper.py session-save
  tmux-helper.py session-restore

Standard library only; runs unchanged on Linux, macOS and Windows (psmux).
Everything is driven through the `tmux` CLI, which psmux also provides.
"""
import ipaddress
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

USAGE = (
    "Usage: tmux-helper.py status-ip {external|local|vpn|all} | "
    "status-cpu {cpu|ram|all} | status-docker | session-save | session-restore"
)

IS_WINDOWS = sys.platform.startswith("win")
IS_DARWIN = sys.platform == "darwin"
IS_LINUX = sys.platform.startswith("linux")

IP_CACHE_TTL = 3600  # 1h


def cache_dir():
    return Path(os.environ.get("TMPDIR") or tempfile.gettempdir())


def run(cmd, timeout=5):
    """Run cmd, return stdout text; '' on any failure (status segments never raise)."""
    try:
        res = subprocess.run(
            cmd, capture_output=True, text=True, timeout=timeout, check=False
        )
    except (OSError, subprocess.SubprocessError):
        return ""
    return res.stdout if res.returncode == 0 else ""


def write_utf8(text):
    """Write text + newline as UTF-8 regardless of the locale's stdout encoding."""
    sys.stdout.buffer.write((text + "\n").encode("utf-8"))
    sys.stdout.buffer.flush()


# ── status-ip ─────────────────────────────────────────────────────────────────


def is_ipv4(value):
    if not re.fullmatch(r"\d{1,3}(\.\d{1,3}){3}", value or ""):
        return False
    try:
        ipaddress.IPv4Address(value)
    except ValueError:
        return False
    return True


def _fetch_external_ip():
    """OpenDNS DNS[118;1:3u lookup first, Cloudflare HTTPS trace as fallback."""
    if shutil.which("dig"):
        out = run(
            ["dig", "+time=2", "+tries=1", "+short", "-4",
             "myip.opendns.com", "@resolver1.opendns.com"],
            timeout=6,
        )
        ip = out.splitlines()[0].strip() if out.strip() else ""
        if is_ipv4(ip):
            return ip
    out = run(
        ["curl", "-4fsS", "--max-time", "3", "https://www.cloudflare.com/cdn-cgi/trace"],
        timeout=6,
    )
    for line in out.splitlines():
        if line.startswith("ip="):
            ip = line[3:].strip()
            return ip if is_ipv4(ip) else ""
    return ""


def get_external_ip():
    cache = cache_dir() / "tmux_external_ip"
    try:
        if time.time() - cache.stat().st_mtime < IP_CACHE_TTL:
            return cache.read_text().strip()
    except OSError:
        pass
    ip = _fetch_external_ip()
    if ip:
        # Atomic write: concurrent tmux clients never see a partial file.
        try:
            tmp = cache.with_name(f"{cache.name}.{os.getpid()}.tmp")
            tmp.write_text(ip + "\n")
            os.replace(tmp, cache)
        except OSError:
            pass
        return ip
    try:  # all lookups failed: stale cache beats nothing
        return cache.read_text().strip()
    except OSError:
        return ""


def get_local_ip():
    if IS_DARWIN:
        iface = ""
        for line in run(["route", "-n", "get", "default"]).splitlines():
            if "interface:" in line:
                iface = line.split()[-1]
        return run(["ipconfig", "getifaddr", iface]).strip() if iface else ""
    if IS_LINUX:
        words = run(["hostname", "-I"]).split()
        if words:
            return words[0]
        m = re.search(r"src (\d+\.\d+\.\d+\.\d+)", run(["ip", "-4", "route", "get", "1"]))
        return m.group(1) if m else ""
    # Windows / other: the address the OS would use to reach the internet
    # (UDP connect sends no packets).
    import socket

    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("192.0.2.1", 9))
            return s.getsockname()[0]
    except OSError:
        return ""


def get_vpn_ip():
    if IS_DARWIN:
        out, pattern = run(["ifconfig"]), r"(utun|ppp)\d+"
        for block in re.split(r"(?m)^(?=\S)", out):
            if re.match(pattern + ":", block):
                m = re.search(r"inet (\d+\.\d+\.\d+\.\d+)", block)
                if m:
                    return f"vpn {m.group(1)}"
    elif IS_LINUX:
        for block in re.split(r"(?m)^(?=\d+: )", run(["ip", "-4", "addr"])):
            if re.match(r"\d+: (tun|tap|wg|ppp)\d*:", block):
                m = re.search(r"inet (\d+\.\d+\.\d+\.\d+)", block)
                if m:
                    return f"vpn {m.group(1)}"
    elif IS_WINDOWS:
        return _windows_vpn_ip(run(["ipconfig"]))
    return ""


def _windows_vpn_ip(ipconfig_out):
    """VPN address from `ipconfig` output (English headers).

    Dial-up style VPNs (Azure VPN, IKEv2, PPTP) show up as "PPP adapter <name>:",
    and WireGuard/Wintun tunnels as "Unknown adapter <name>:". Physical and
    Hyper-V adapters are "Ethernet adapter" / "Wireless LAN adapter".
    """
    for block in re.split(r"(?m)^(?=\S)", ipconfig_out):
        if re.match(r"(PPP|Unknown) adapter .*:", block):
            m = re.search(r"IPv4 Address[ .]*: (\d+\.\d+\.\d+\.\d+)", block)
            if m:
                return f"vpn {m.group(1)}"
    return ""


def cmd_status_ip(mode):
    if mode == "external":
        out = get_external_ip()
    elif mode == "local":
        out = get_local_ip()
    elif mode == "vpn":
        out = get_vpn_ip()
    elif mode == "all":
        vpn = get_vpn_ip()
        out = f"↑{get_external_ip()} ↓{get_local_ip()}{' ' + vpn if vpn else ''}"
    else:
        return usage_error()
    if out:
        write_utf8(out)
    return 0


# ── status-cpu ────────────────────────────────────────────────────────────────


def color_for(pct):
    if pct >= 80:
        return "red"
    if pct >= 50:
        return "yellow"
    return "green"


def fmt(label, pct):
    return f"#[fg={color_for(pct)}]{label}:{pct}%#[default]"


def _windows_cpu_times():
    import ctypes
    from ctypes import wintypes

    class FILETIME(ctypes.Structure):
        _fields_ = [("lo", wintypes.DWORD), ("hi", wintypes.DWORD)]

    idle, kernel, user = FILETIME(), FILETIME(), FILETIME()
    ctypes.windll.kernel32.GetSystemTimes(
        ctypes.byref(idle), ctypes.byref(kernel), ctypes.byref(user)
    )
    val = lambda f: (f.hi << 32) | f.lo  # noqa: E731
    # kernel time already includes idle time
    return val(idle), val(kernel) + val(user)


def _linux_cpu_times():
    fields = Path("/proc/stat").read_text().splitlines()[0].split()[1:]
    user, nice, system, idle, iowait, irq, softirq, steal = (int(x) for x in fields[:8])
    idle_all = idle + iowait
    return idle_all, user + nice + system + idle_all + irq + softirq + steal


def _darwin_cpu_times():
    """Cumulative (idle, total) CPU ticks since boot, from the Mach host call
    behind top/Activity Monitor. No subprocess, so cheap enough per refresh."""
    import ctypes

    lib = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    lib.mach_host_self.restype = ctypes.c_uint
    ticks = (ctypes.c_uint * 4)()  # user, system, idle, nice
    count = ctypes.c_uint(4)
    HOST_CPU_LOAD_INFO = 3
    if lib.host_statistics(lib.mach_host_self(), HOST_CPU_LOAD_INFO, ticks, ctypes.byref(count)):
        raise OSError("host_statistics failed")
    user, system, idle, nice = (int(t) for t in ticks)
    return idle, user + system + idle + nice


def cpu_percentage():
    try:
        if IS_DARWIN:
            idle, total = _darwin_cpu_times()
        elif IS_WINDOWS:
            idle, total = _windows_cpu_times()
        else:
            idle, total = _linux_cpu_times()
    except (OSError, ValueError, AttributeError):
        return 0
    # Counters are cumulative since boot: diff against the previous sample.
    cache = cache_dir() / "tmux_cpu_stat"
    pct = 0
    try:
        prev_total, prev_idle = (int(x) for x in cache.read_text().split())
        dtotal, didle = total - prev_total, idle - prev_idle
        if dtotal > 0:
            pct = 100 * (dtotal - didle) // dtotal
    except (OSError, ValueError):
        pass
    try:
        cache.write_text(f"{total} {idle}\n")
    except OSError:
        pass
    return max(0, min(100, pct))


def _darwin_ram_percentage(vm_stat_out, memsize):
    """Used RAM %, counting inactive/speculative (reclaimable cache) as available.

    Counting only 'Pages free' as available makes a healthy Mac read ~99%.
    """
    page = int(re.search(r"page size of (\d+) bytes", vm_stat_out).group(1))
    pages = {k: int(v) for k, v in re.findall(r"Pages ([a-z ]+):\s+(\d+)\.", vm_stat_out)}
    total = memsize // page
    available = pages["free"] + pages["inactive"] + pages["speculative"]
    return max(0, min(100, 100 * (total - available) // total)) if total else 0


def ram_percentage():
    try:
        if IS_LINUX:
            info = {}
            for line in Path("/proc/meminfo").read_text().splitlines():
                key, _, rest = line.partition(":")
                info[key] = int(rest.split()[0])
            total = info["MemTotal"]
            return 100 * (total - info["MemAvailable"]) // total if total else 0
        if IS_DARWIN:
            return _darwin_ram_percentage(run(["vm_stat"]), int(run(["sysctl", "-n", "hw.memsize"])))
        if IS_WINDOWS:
            import ctypes

            class MEMORYSTATUSEX(ctypes.Structure):
                _fields_ = [
                    ("dwLength", ctypes.c_ulong), ("dwMemoryLoad", ctypes.c_ulong),
                    ("ullTotalPhys", ctypes.c_ulonglong), ("ullAvailPhys", ctypes.c_ulonglong),
                    ("ullTotalPageFile", ctypes.c_ulonglong), ("ullAvailPageFile", ctypes.c_ulonglong),
                    ("ullTotalVirtual", ctypes.c_ulonglong), ("ullAvailVirtual", ctypes.c_ulonglong),
                    ("ullAvailExtendedVirtual", ctypes.c_ulonglong),
                ]

            st = MEMORYSTATUSEX()
            st.dwLength = ctypes.sizeof(MEMORYSTATUSEX)
            ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(st))
            return int(st.dwMemoryLoad)
    except (OSError, ValueError, KeyError, AttributeError):
        pass
    return 0


def cmd_status_cpu(mode):
    if mode == "cpu":
        out = fmt("CPU", cpu_percentage())
    elif mode == "ram":
        out = fmt("RAM", ram_percentage())
    elif mode == "all":
        out = f"{fmt('CPU', cpu_percentage())} {fmt('RAM', ram_percentage())}"
    else:
        return usage_error()
    write_utf8(out)
    return 0


# ── status-docker ─────────────────────────────────────────────────────────────


def docker_count():
    if not shutil.which("docker"):
        return 0
    return len(run(["docker", "ps", "-q"]).split())


def cmd_status_docker():
    write_utf8(str(docker_count()))
    return 0


# ── session save / restore ────────────────────────────────────────────────────

SHELLS = {
    "bash", "zsh", "sh", "fish", "-bash", "-zsh", "-sh", "-fish",
    # Windows (psmux): pane_current_command is the bare process name
    "pwsh", "powershell", "cmd",
}


def save_dir():
    return Path(os.environ.get("TMUX_SESSION_SAVE_DIR") or Path.home() / ".tmux" / "session-save")


def tmux(*args):
    """Run a tmux command; return (returncode, stdout)."""
    try:
        res = subprocess.run(["tmux", *args], capture_output=True, text=True, check=False)
    except OSError:
        return 127, ""
    return res.returncode, res.stdout


def is_shell(cmdline):
    words = cmdline.split(None, 1)
    return bool(words) and words[0].lower().removesuffix(".exe") in SHELLS


# Processes that psmux/Windows start beside the program in a pane; never the
# thing to relaunch.
_WIN_IGNORED = {"conhost", "openconsole", "wslhost"}


def _windows_foreground_from_procs(procs, pid):
    """Command to relaunch for the pane whose shell is `pid`.

    procs: dicts with ProcessId, ParentProcessId, Name, CommandLine. Walks down
    from the pane's shell to the first non-shell child (the program the user
    started, e.g. lazygit) and returns "name args"; its own children (e.g. the
    git lazygit spawns) are ignored. '' when the shell is idle.
    """
    kids = {}
    for p in procs:
        kids.setdefault(str(p.get("ParentProcessId")), []).append(p)
    node = str(pid)
    for _ in range(8):  # nested shells: descend; bounded against cycles
        cand = [
            k for k in kids.get(node, [])
            if str(k.get("Name", "")).lower().removesuffix(".exe") not in _WIN_IGNORED
        ]
        if not cand:
            return ""
        child = cand[0]
        name = str(child.get("Name", "")).lower().removesuffix(".exe")
        if name in SHELLS:
            node = str(child.get("ProcessId"))
            continue
        cmdline = str(child.get("CommandLine") or "").strip()
        # Drop the executable (quoted or not) and keep its arguments.
        m = re.match(r'^(?:"[^"]*"|\S+)\s*(.*)$', cmdline)
        args = m.group(1).strip() if m else ""
        return f"{name} {args}".strip()
    return ""


def windows_foreground_cmdline(pid):
    if not pid:
        return ""
    script = (
        "Get-CimInstance Win32_Process | "
        "Select-Object ProcessId,ParentProcessId,Name,CommandLine | ConvertTo-Json -Compress"
    )
    out = ""
    for shell in ("pwsh", "powershell"):
        out = run([shell, "-NoLogo", "-NoProfile", "-Command", script], timeout=15)
        if out:
            break
    try:
        procs = json.loads(out) if out else []
    except ValueError:
        return ""
    if isinstance(procs, dict):
        procs = [procs]
    return _windows_foreground_from_procs(procs, pid)



def foreground_cmdline(tty, pid=""):
    """Best-effort command line of the pane's foreground program (ps on Unix, process tree on Windows).

    Zombies are skipped: a short-lived child can stay in the tty's foreground
    process group after exiting, and ps then reports "[name] <defunct>".
    """
    if IS_WINDOWS:
        return windows_foreground_cmdline(pid)
    if not tty:
        return ""
    line = ""
    for row in run(["ps", "-o", "stat=,args=", "-t", tty.removeprefix("/dev/")]).splitlines():
        parts = row.strip().split(None, 1)
        if len(parts) == 2 and "+" in parts[0] and "Z" not in parts[0]:
            line = parts[1]
    return line


def cmd_session_save():
    out_dir = save_dir()
    out_dir.mkdir(parents=True, exist_ok=True)
    _, windows = tmux(
        "list-windows", "-a", "-F",
        "#{session_name}\t#{window_index}\t#{window_name}\t#{window_layout}\t#{window_active}",
    )
    (out_dir / "windows.tsv").write_text(windows, encoding="utf-8")

    _, panes = tmux(
        "list-panes", "-a", "-F",
        "#{session_name}\t#{window_index}\t#{pane_index}\t#{pane_active}\t"
        "#{pane_current_path}\t#{pane_current_command}\t#{pane_tty}\t#{pane_pid}",
    )
    lines = []
    for row in panes.splitlines():
        session, win_idx, pane_idx, active, path, cmd, tty, pid = row.split("\t")
        lines.append("\t".join(
            [session, win_idx, pane_idx, active, path, foreground_cmdline(tty, pid) or cmd]
        ) + "\n")
    (out_dir / "panes.tsv").write_text("".join(lines), encoding="utf-8")

    count = len(windows.splitlines())
    tmux("display-message", f"tmux session saved ({count} windows)")
    return 0


def session_is_lone_default(session):
    """An existing session holding one window with one pane at an idle shell."""
    _, wins = tmux("list-windows", "-t", f"={session}")
    _, panes = tmux("list-panes", "-t", f"={session}", "-F", "#{pane_current_command}")
    return len(wins.splitlines()) == 1 and len(panes.splitlines()) == 1 and is_shell(panes.strip())


def shell_quote(path):
    if IS_WINDOWS:
        return '"' + path.replace('"', '""') + '"'
    import shlex

    return shlex.quote(path)


def cmd_session_restore():
    out_dir = save_dir()
    windows_f, panes_f = out_dir / "windows.tsv", out_dir / "panes.tsv"
    if not (windows_f.is_file() and panes_f.is_file()):
        tmux("display-message", f"No saved session found in {out_dir}")
        return 1

    panes = [r.split("\t") for r in panes_f.read_text(encoding="utf-8").splitlines() if r]
    created, skipped = [], []
    restored = 0

    for row in windows_f.read_text(encoding="utf-8").splitlines():
        if not row:
            continue
        session, win_idx, win_name, layout, active = row.split("\t")
        if session in skipped:
            continue

        is_new = adopt = False
        if session not in created:
            if tmux("has-session", "-t", f"={session}")[0] == 0:
                if session_is_lone_default(session):
                    adopt = True
                else:
                    skipped.append(session)
                    continue
            else:
                is_new = True
            created.append(session)

        win_panes = sorted(
            (p for p in panes if p[0] == session and p[1] == win_idx), key=lambda p: int(p[2])
        )
        if not win_panes:
            continue

        first_path = win_panes[0][4]
        # Target windows and panes by id, never by name or index: names are not
        # unique (and are patterns: '*', '?', '['), and psmux counts the index in
        # `-t <window>.<n>` from 0 regardless of pane-base-index, so `.1` would
        # hit the second pane.
        if is_new:
            _, out = tmux("new-session", "-d", "-P", "-F", "#{window_id}",
                          "-s", session, "-n", win_name, "-c", first_path)
            target = out.strip()
        elif adopt:
            _, out = tmux("list-windows", "-t", f"={session}", "-F", "#{window_id}")
            target = out.strip()
            tmux("rename-window", "-t", target, win_name)
        else:
            _, out = tmux("new-window", "-P", "-F", "#{window_id}",
                          "-t", f"{session}:", "-n", win_name, "-c", first_path)
            target = out.strip()
        if not target:
            continue

        # The window holds one pane right now: that is the first saved pane.
        _, out = tmux("list-panes", "-t", target, "-F", "#{pane_id}")
        first_id = out.split()[0] if out.split() else ""
        if not first_id:
            continue
        pane_ids = [first_id]  # same order as win_panes
        if adopt:
            tmux("send-keys", "-t", first_id, f"cd {shell_quote(first_path)}", "Enter")

        for pane in win_panes[1:]:
            _, out = tmux("split-window", "-d", "-P", "-F", "#{pane_id}",
                          "-t", target, "-c", pane[4])
            pane_ids.append(out.strip())
        tmux("select-layout", "-t", target, layout)

        active_id = None
        for pane, pane_id in zip(win_panes, pane_ids):
            if not pane_id:
                continue
            cmd = pane[5] if len(pane) > 5 else ""
            if cmd and not is_shell(cmd):
                tmux("send-keys", "-t", pane_id, cmd, "Enter")
            if pane[3] == "1":
                active_id = pane_id
        if active_id:
            tmux("select-pane", "-t", active_id)
        if active == "1":
            tmux("select-window", "-t", target)
        restored += 1

    suffix = f"; skipped existing: {' '.join(skipped)}" if skipped else ""
    tmux("display-message", f"tmux session restored ({restored} windows{suffix})")
    return 0


# ── CLI ───────────────────────────────────────────────────────────────────────


def usage_error():
    print(USAGE, file=sys.stderr)
    return 1


def main(argv):
    if not argv:
        return usage_error()
    cmd, args = argv[0], argv[1:]
    if cmd == "status-ip" and len(args) <= 1:
        return cmd_status_ip(args[0] if args else "all")
    if cmd == "status-cpu" and len(args) <= 1:
        return cmd_status_cpu(args[0] if args else "all")
    if cmd == "status-docker" and not args:
        return cmd_status_docker()
    if cmd == "session-save" and not args:
        return cmd_session_save()
    if cmd == "session-restore" and not args:
        return cmd_session_restore()
    return usage_error()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
