"""Per-user scheduling for the standalone ruleset updater."""
import fcntl
import os
import plistlib
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path


LABEL = "com.vinvc.sing-run.ruleset-update"
UNIT = "sing-run-ruleset-update"
WORKER = Path(__file__).resolve().with_name("ruleset.py")


def atomic_write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        name = Path(tmp.name)
        try:
            tmp.write(data)
            tmp.flush()
            os.replace(name, path)
        finally:
            name.unlink(missing_ok=True)


def run(*args, check=True):
    result = subprocess.run(args, capture_output=True, text=True)
    if check and result.returncode:
        raise RuntimeError(result.stderr.strip() or f"{args[0]} 返回 {result.returncode}")
    return result


def worker_args(directory):
    # Pin the paths needed by the non-interactive job without importing shell rc files.
    paths = []
    for tool in ("curl", "sing-box"):
        binary = shutil.which(tool)
        if not binary:
            raise ValueError(f"找不到 {tool}")
        paths.append(str(Path(binary).absolute().parent))
    paths.extend(os.defpath.split(os.pathsep))
    env_path = os.pathsep.join(dict.fromkeys(paths))
    return [sys.executable, "-B", str(WORKER), "--directory", str(directory.absolute()), "update"], env_path


class LaunchAgent:
    def __init__(self):
        self.unit = Path.home() / "Library/LaunchAgents" / (LABEL + ".plist")
        self.domain = f"gui/{os.getuid()}"
        self.target = f"{self.domain}/{LABEL}"
        self.files = [self.unit]

    def definition(self, at, args, env_path):
        hour, minute = map(int, at.split(":"))
        return {self.unit: plistlib.dumps({
            "Label": LABEL, "ProgramArguments": args,
            "EnvironmentVariables": {"PATH": env_path},
            "StartCalendarInterval": {"Hour": hour, "Minute": minute},
        })}

    def configured_time(self):
        calendar = plistlib.loads(self.unit.read_bytes())["StartCalendarInterval"]
        return "{Hour:02d}:{Minute:02d}".format(**calendar)

    def worker_exists(self):
        args = plistlib.loads(self.unit.read_bytes())["ProgramArguments"]
        return Path(args[0]).is_file() and Path(args[2]).is_file()

    def active(self):
        return run("launchctl", "print", self.target, check=False).returncode == 0

    def start(self):
        run("launchctl", "bootstrap", self.domain, str(self.unit))

    def stop(self):
        if self.active():
            deadline = time.monotonic() + 240
            while re.search(r"^\s*pid = \d+", run("launchctl", "print", self.target).stdout, re.M):
                if time.monotonic() >= deadline:
                    raise RuntimeError("自动更新正在运行，请稍后再试")
                time.sleep(0.25)
            run("launchctl", "bootout", self.target)
            for _ in range(100):
                if not self.active():
                    return
                time.sleep(0.05)
            raise RuntimeError("launchd 任务仍在卸载")


def systemd_quote(word):
    if any(c in word for c in "\n\r\x00"):
        raise ValueError("systemd 任务路径含不支持的字符")
    return '"' + word.replace('\\', '\\\\').replace('"', '\\"').replace('%', '%%') + '"'


class UserTimer:
    def __init__(self):
        config_dir = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
        folder = config_dir / "systemd/user"
        self.unit = folder / (UNIT + ".timer")
        self.service = folder / (UNIT + ".service")
        self.files = [self.unit, self.service]

    def definition(self, at, args, env_path):
        command = " ".join(systemd_quote(arg.replace("$", "$$")) for arg in args)
        service = (f"[Unit]\nDescription=Update sing-run rule sets\n[Service]\nType=oneshot\n"
                   f"Environment={systemd_quote('PATH=' + env_path)}\nExecStart={command}\n")
        timer = (f"[Unit]\nDescription=Daily sing-run rule set update\n[Timer]\n"
                 f"OnCalendar=*-*-* {at}:00\nPersistent=true\n[Install]\nWantedBy=timers.target\n")
        return {self.unit: timer.encode(), self.service: service.encode()}

    def configured_time(self):
        match = re.search(r"^OnCalendar=\*-\*-\* (\d\d:\d\d):00$", self.unit.read_text(), re.M)
        if not match:
            raise ValueError("无法读取 timer 时间")
        return match[1]

    def worker_exists(self):
        text = self.service.read_text()
        for line in text.splitlines():
            if line.startswith("ExecStart="):
                args = shlex.split(line[len("ExecStart="):].replace("%%", "%").replace("$$", "$"))
                return Path(args[0]).is_file() and Path(args[2]).is_file()
        return False

    def unit_state(self, check):
        result = run("systemctl", "--user", check, "--quiet", self.unit.name, check=False)
        return result.returncode == 0

    def active(self):
        return self.unit_state("is-active") and self.unit_state("is-enabled")

    def start(self):
        run("systemctl", "--user", "daemon-reload")
        run("systemctl", "--user", "enable", "--now", self.unit.name)

    def stop(self):
        if self.unit_state("is-enabled"):
            run("systemctl", "--user", "disable", "--now", self.unit.name)
        elif self.unit_state("is-active"):
            run("systemctl", "--user", "stop", self.unit.name)


def backend():
    if sys.platform == "darwin":
        agent = LaunchAgent()
        if subprocess.run(["launchctl", "print", agent.domain], stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL).returncode == 0:
            return agent
        return None
    if sys.platform.startswith("linux") and shutil.which("systemctl"):
        if run("systemctl", "--user", "show", "--property=Version", "--value", check=False).returncode == 0:
            return UserTimer()
    return None


UNAVAILABLE = "当前环境无可用用户调度器，可由宿主机定时运行 ruleset update"


def status():
    scheduler = backend()
    if scheduler is None:
        return UNAVAILABLE
    active = scheduler.active()
    if not scheduler.unit.exists():
        return "任务已加载但配置文件缺失" if active else "关闭"
    try:
        at = scheduler.configured_time()
        if not scheduler.worker_exists():
            return f"每日 {at}，更新程序路径已失效，请重新执行 auto on"
    except (IndexError, KeyError, OSError, ValueError, plistlib.InvalidFileException):
        return "任务配置无法读取"
    if not active:
        return f"每日 {at}，配置已存在但调度器未启用"
    return f"开启，每日 {at}（本地时间）"


def configure(action, at, directory):
    if action == "on" and not re.fullmatch(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]", at):
        raise ValueError("时间格式为 HH:MM，例如 03:30")
    scheduler = backend()
    if scheduler is None:
        raise RuntimeError(UNAVAILABLE)
    directory.mkdir(parents=True, exist_ok=True)
    with (directory / ".schedule.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        return apply_schedule(scheduler, action, at, directory)


def apply_schedule(scheduler, action, at, directory):
    if action == "off":
        scheduler.stop()
        for path in scheduler.files:
            path.unlink(missing_ok=True)
        if isinstance(scheduler, UserTimer):
            run("systemctl", "--user", "daemon-reload")
        if scheduler.active():
            raise RuntimeError("调度器仍在运行")
        print("定时更新已关闭")
        return 0

    definition = scheduler.definition(at, *worker_args(directory))
    previous = {p: p.read_bytes() for p in scheduler.files if p.exists()}
    was_active = scheduler.active()
    if previous != definition or not was_active:
        scheduler.stop()
        try:
            for path, data in definition.items():
                atomic_write(path, data)
            scheduler.start()
            if not scheduler.active():
                raise RuntimeError("注册后未能确认调度器已启用")
        except (OSError, RuntimeError):
            scheduler.stop()
            for path in definition:
                if path in previous:
                    atomic_write(path, previous[path])
                else:
                    path.unlink(missing_ok=True)
            if was_active:
                scheduler.start()
            raise
    print(f"定时更新已开启，每日 {at}（本地时间）")
    return 0
