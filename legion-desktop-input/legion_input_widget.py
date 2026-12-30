#!/usr/bin/env python3
"""Profile and configuration operations for the Noctalia Legion plugin."""

import argparse
from contextlib import contextmanager, suppress
from copy import deepcopy
from dataclasses import dataclass
import fcntl
from functools import cached_property
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import unquote, urlsplit

PROJECT = "noctalia-legion-desktop-input"
DAEMON = "legion-desktop-input"
UNIT = f"{DAEMON}.service"
MAX_INPUT = 2 * 1024 * 1024


class WidgetError(Exception):
    pass


def absolute(value):
    path = Path(value)
    if not path.is_absolute():
        raise WidgetError(f"Expected an absolute path, got {value!r}.")
    return path


def env_path(*keys):
    for key in keys:
        if value := os.environ.get(key):
            return absolute(value)
    return None


def app_path(complete, root, default, *, project_root=False):
    override = env_path(complete)
    if override is not None:
        return override
    base = env_path("PROJECT_DATA_HOME") if project_root else None
    return (base or env_path(root) or Path.home() / default) / PROJECT


def widget_paths():
    runtime = env_path("XDG_RUNTIME_DIR")
    return {
        "data": app_path("APP_DATA_DIR", "XDG_DATA_HOME", ".local/share", project_root=True),
        "config": app_path("APP_CONFIG_DIR", "XDG_CONFIG_HOME", ".config"),
        "state": app_path("APP_STATE_DIR", "XDG_STATE_HOME", ".local/state"),
        "cache": app_path("APP_CACHE_DIR", "XDG_CACHE_HOME", ".cache"),
        "runtime": env_path("APP_RUNTIME_DIR") or (runtime / PROJECT if runtime else None),
    }


def daemon_runtime(environment=None):
    if environment is None:
        if override := env_path("LEGION_WIDGET_DAEMON_RUNTIME"):
            return override
        environment = {"XDG_RUNTIME_DIR": os.environ.get("XDG_RUNTIME_DIR")}
    if runtime := environment.get("APP_RUNTIME_DIR"):
        return absolute(runtime)
    if runtime := environment.get("XDG_RUNTIME_DIR"):
        return absolute(runtime) / DAEMON
    return None


def daemon_config(environment):
    if base := environment.get("APP_CONFIG_DIR"):
        return absolute(base) / "config.json"
    if root := environment.get("XDG_CONFIG_HOME"):
        return absolute(root) / DAEMON / "config.json"
    home = absolute(environment["HOME"]) if environment.get("HOME") else Path.home()
    return home / ".config" / DAEMON / "config.json"


def object_value(value, label):
    if not isinstance(value, dict):
        raise WidgetError(f"{label} must be a JSON object.")
    return value


def json_text(value):
    return json.dumps(value, ensure_ascii=False, allow_nan=False, separators=(",", ":"))


def read_object(content, label):
    try:
        value = json.loads(content)
        json_text(value).encode("utf-8")
    except (ValueError, RecursionError) as error:
        raise WidgetError(f"{label} is invalid JSON. {error}") from error
    return object_value(value, label)


def json_data(value):
    return (json.dumps(value, ensure_ascii=False, allow_nan=False, indent=2) + "\n").encode()


def config_field(request, field="config"):
    if f"{field}Text" in request:
        return read_object(request[f"{field}Text"], field)
    return object_value(request.get(field), field)


def config_payload(**values):
    return {**values, **{f"{key}Text": json_text(value) for key, value in values.items()}}


def merge(default, override):
    """Match the daemon merge, including its mutually exclusive binding forms."""
    if not isinstance(default, dict) or not isinstance(override, dict):
        return deepcopy(override)
    binding_keys = {"key", "action", "command", "disabled"}
    direction_keys = {"negative", "positive"}
    if (
        binding_keys.intersection(override)
        or ("relative" in override and direction_keys.intersection(default))
        or ("relative" in default and direction_keys.intersection(override))
        or "disabled" in default
    ):
        return deepcopy(override)
    result = deepcopy(default)
    for key, value in override.items():
        result[key] = merge(default.get(key), value)
    return result


def fsync_directory(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


@contextmanager
def staged(path, data):
    fd, temporary = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    candidate = Path(temporary)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        yield candidate
    finally:
        candidate.unlink(missing_ok=True)


def atomic_write(path, data, *, overwrite=True):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with staged(path, data) as candidate:
        if overwrite:
            os.replace(candidate, path)
        else:
            try:
                os.link(candidate, path)
            except FileExistsError as error:
                raise WidgetError(f"{path} already exists.") from error
    fsync_directory(path.parent)


def optional_bytes(path):
    try:
        return path.read_bytes()
    except FileNotFoundError:
        return None


def restore(path, previous):
    if previous is None:
        path.unlink(missing_ok=True)
        fsync_directory(path.parent)
    else:
        atomic_write(path, previous)


@contextmanager
def file_lock(path):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise WidgetError(f"{path} must be a regular file.")
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def run(argv, *, env=None, timeout=15):
    try:
        return subprocess.run(argv, capture_output=True, text=True, errors="replace", env=env, timeout=timeout)
    except FileNotFoundError as error:
        raise WidgetError(f"{argv[0]} was not found.") from error
    except subprocess.TimeoutExpired as error:
        raise WidgetError(f"{argv[0]} did not respond in {timeout} seconds.") from error


def checked(argv, label, **kwargs):
    result = run(argv, **kwargs)
    if result.returncode:
        detail = (result.stderr or result.stdout).strip()
        raise WidgetError(f"{label}. {detail}" if detail else f"{label} (exit {result.returncode}).")
    return result.stdout


def properties(output):
    return dict(line.split("=", 1) for line in output.splitlines() if "=" in line)


def exec_start(value):
    program = re.search(r"^\{ path=(.*?) ; argv\[\]=(.*?) ; ", value)
    if not program:
        raise WidgetError("Cannot read the daemon arguments from the user service.")
    path, command = program.groups()
    argv = shlex.split(command)
    return [path, *argv[1:]]


def live_process(pid):
    if not pid.isdecimal() or pid == "0":
        return None, {}
    proc = Path("/proc") / pid
    try:
        argv = [os.fsdecode(arg) for arg in (proc / "cmdline").read_bytes().split(b"\0") if arg]
    except OSError:
        return None, {}
    try:
        assignments = (proc / "environ").read_bytes().split(b"\0")
        environment = dict(os.fsdecode(value).split("=", 1) for value in assignments if b"=" in value)
    except OSError:
        environment = {}
    return argv, environment


def service_unit_file():
    for path in [
        (env_path("XDG_CONFIG_HOME") or Path.home() / ".config") / "systemd" / "user" / UNIT,
        Path("/etc/systemd/user") / UNIT,
    ]:
        try:
            directives = {}
            for line in path.read_text().splitlines():
                if line.startswith("ExecStart="):
                    directives["ExecStart"] = line.removeprefix("ExecStart=")
                elif line.startswith("Environment="):
                    directives["Environment"] = directives.get("Environment", "") + " " + line.removeprefix("Environment=")
            return directives
        except FileNotFoundError:
            continue
    return {}


def argument(argv, flag):
    if flag not in argv:
        return None
    index = argv.index(flag) + 1
    if index >= len(argv):
        raise WidgetError(f"The user service has no path for {flag}.")
    return absolute(argv[index])


@dataclass
class Backend:
    program: str
    config: Path
    fallback: Path | None
    manager_available: bool
    known_inputplumber: bool
    runtime: Path | None

    @classmethod
    def locate(cls):
        try:
            result = run([
                "systemctl", "--user", "show", UNIT,
                "--property=ExecStart,MainPID,Environment",
            ])
            unit = properties(result.stdout) if result.returncode == 0 else {}
        except WidgetError:
            unit = {}
        argv = []
        environment = {key: value for key, value in os.environ.items() if not key.startswith("APP_")}
        manager_available = bool(unit.get("ExecStart"))
        if manager_available:
            metadata_argv = exec_start(unit["ExecStart"])
            process_argv, process_env = live_process(unit.get("MainPID", "0"))
            if process_argv and Path(process_argv[0]).name == Path(metadata_argv[0]).name:
                argv = process_argv
            else:
                argv = metadata_argv
            if process_env:
                environment = process_env
            else:
                result = run(["systemctl", "--user", "show-environment"])
                if result.returncode == 0:
                    environment.update(properties(result.stdout))
                environment.update(
                    assignment.split("=", 1) for assignment in shlex.split(unit.get("Environment", ""))
                    if "=" in assignment
                )
        else:
            unit = service_unit_file()
            if unit.get("ExecStart"):
                argv = shlex.split(unit["ExecStart"])
        if argv and not Path(argv[0]).is_absolute() and manager_available:
            argv[0] = metadata_argv[0]
        program = argv[0] if argv else os.environ.get("LEGION_WIDGET_DAEMON") or shutil.which(DAEMON)
        if not program:
            raise WidgetError(f"Could not find {DAEMON}. Install its InputPlumber user service.")
        return cls(
            program=program,
            config=argument(argv, "--config") or daemon_config(environment),
            fallback=argument(argv, "--fallback-config"),
            manager_available=manager_available,
            known_inputplumber="LEGION_TARGET=" in unit.get("Environment", "")
            or bool(environment.get("LEGION_TARGET")),
            runtime=daemon_runtime(environment),
        )

    @cached_property
    def capabilities(self):
        result = run([self.program, "--capabilities"])
        available = read_object(result.stdout, "Daemon capabilities") if result.returncode == 0 else {}
        return {
            "backend": available.get("backend") or ("inputplumber" if self.known_inputplumber else None),
            "perStick": available.get("per_stick") is True,
            "liveReload": available.get("live_reload") is True,
            "telemetry": available.get("telemetry_version") == 1,
        }

    @cached_property
    def defaults(self):
        return read_object(checked([self.program, "--defaults"], "Could not read daemon defaults"), "Daemon defaults")

    @property
    def apply_problem(self):
        resolved = self.config.resolve()
        if resolved.is_relative_to("/nix/store"):
            return f"The user service uses immutable configuration at {resolved}. Switch it to a writable user config."
        if not self.manager_available:
            return f"The systemd user service {UNIT} is unavailable."
        parent = resolved.parent
        while not parent.exists():
            parent = parent.parent
        if not os.access(parent, os.W_OK | os.X_OK):
            return f"The user configuration directory {parent} is not writable."
        if resolved.exists() and not resolved.is_file():
            return f"The user configuration {resolved} must be a regular file."
        return None

    def current(self, path=None):
        path = self.config if path is None else path
        raw = optional_bytes(path)
        if raw is None and self.fallback is not None:
            path = self.fallback
            raw = optional_bytes(path)
        return (read_object(raw, str(path)), str(path)) if raw is not None else ({}, None)

    def validate(self, candidate):
        checked([self.program, "--config", str(candidate), "--check"], "The daemon rejected the configuration")

    def activate(self):
        if self.capabilities["liveReload"]:
            environment = dict(os.environ)
            if self.runtime is not None:
                environment["APP_RUNTIME_DIR"] = str(self.runtime)
            checked([self.program, "--reload"], "Could not reload the daemon", env=environment)
        else:
            checked(["systemctl", "--user", "restart", UNIT], "Could not restart the daemon")
            time.sleep(0.2)
            checked(["systemctl", "--user", "is-active", UNIT], "The daemon did not stay active")


def state():
    runtime = daemon_runtime()
    layer = None
    telemetry = None
    if runtime is not None:
        if raw := optional_bytes(runtime / "layer"):
            layer = raw.decode().strip() or None
        if raw := optional_bytes(runtime / "telemetry.json"):
            sample = read_object(raw, "Daemon telemetry")
            # Ignore a stale sample left behind if the daemon was killed.
            try:
                age = time.time() - (runtime / "telemetry.json").stat().st_mtime
            except FileNotFoundError:
                age = float("inf")
            if sample.get("version") == 1 and age < 3:
                telemetry = sample
                layer = sample.get("layer")
    return {"layer": layer, "telemetry": telemetry}


def profile_name(request, key="name"):
    name = request.get(key)
    if (
        not isinstance(name, str) or name != name.strip() or not 1 <= len(name) <= 80
        or any(ord(char) < 32 or ord(char) == 127 for char in name)
    ):
        raise WidgetError("Enter a profile name with 1 to 80 characters.")
    return name


def external_path(request):
    value = request.get("path")
    if not isinstance(value, str) or not value:
        raise WidgetError("Enter an absolute path to a profile file.")
    if value.startswith("file:"):
        url = urlsplit(value)
        if url.netloc not in ("", "localhost") or url.query or url.fragment:
            raise WidgetError("Select a local profile file.")
        value = unquote(url.path, errors="strict")
    return absolute(Path(value).expanduser())


class Widget:
    def __init__(self):
        self.data = widget_paths()["data"]
        self.profile_file = self.data / "profiles.json"

    @cached_property
    def daemon(self):
        return Backend.locate()

    def profiles(self):
        raw = optional_bytes(self.profile_file)
        if raw is None:
            return {"version": 1, "profiles": {}, "activeProfile": None}
        store = read_object(raw, str(self.profile_file))
        if store.get("version") != 1:
            raise WidgetError("The profile store version is unsupported.")
        object_value(store.get("profiles"), "Profiles")
        return store

    def profile_list(self, store):
        return {"profiles": sorted(store["profiles"], key=str.casefold)}

    def profile_config(self, store, name):
        if name not in store["profiles"]:
            raise WidgetError(f"No profile named {name!r}.")
        return object_value(store["profiles"][name], "Profile configuration")

    def config_view(self, config):
        return config_payload(config=config, effective=merge(self.daemon.defaults, config))

    def load(self, store=None):
        store = self.profiles() if store is None else store
        config, source = self.daemon.current()
        active = store.get("activeProfile")
        if store["profiles"].get(active) != config:
            active = None
        problem = self.daemon.apply_problem
        return {
            **self.config_view(config),
            **config_payload(defaults=self.daemon.defaults),
            **self.profile_list(store),
            "activeProfile": active,
            "capabilities": self.daemon.capabilities,
            "configPath": str(self.daemon.config),
            "configSource": source,
            "runtimePath": str(self.daemon.runtime) if self.daemon.runtime else None,
            "configWritable": not problem,
            "applyProblem": problem,
        }

    def apply(self, request):
        config = config_field(request)
        name = None
        if request.get("profile") is not None:
            name = profile_name(request, "profile")
        if problem := self.daemon.apply_problem:
            raise WidgetError(problem)
        if self.daemon.capabilities["backend"] == "hidraw":
            raise WidgetError("Use the InputPlumber build of legion-desktop-input.")
        path = self.daemon.config.resolve()
        new_config = json_data(config)
        with file_lock(self.data / ".profiles.lock"), file_lock(path.with_name(f".{path.name}.widget.lock")):
            store = self.profiles()
            if name is not None:
                self.profile_config(store, name)
            previous = optional_bytes(path)
            current, _ = self.daemon.current(path)
            previous_store = optional_bytes(self.profile_file)
            if "expectedConfig" in request or "expectedConfigText" in request:
                if config_field(request, "expectedConfig") != current:
                    raise WidgetError("The daemon configuration changed since it was opened. Reload it before applying.")
            update_store = name is not None or store.get("activeProfile") is not None
            if name is not None:
                store["profiles"][name] = config
            store["activeProfile"] = name
            new_store = json_data(store) if update_store else None
            with staged(path, new_config) as candidate:
                self.daemon.validate(candidate)
                if optional_bytes(path) != previous:
                    raise WidgetError("The daemon configuration changed during validation. Reload it before applying.")
                os.replace(candidate, path)
                try:
                    fsync_directory(path.parent)
                    self.daemon.activate()
                    if new_store is not None:
                        atomic_write(self.profile_file, new_store)
                except (WidgetError, OSError) as error:
                    try:
                        if optional_bytes(path) != new_config:
                            raise WidgetError("Another process changed the configuration after it was written.")
                        restore(path, previous)
                        if new_store is not None and optional_bytes(self.profile_file) == new_store:
                            restore(self.profile_file, previous_store)
                        self.daemon.activate()
                    except (WidgetError, OSError) as rollback:
                        raise WidgetError(f"{error} Rollback could not complete. {rollback}") from error
                    raise WidgetError(f"{error} The previous configuration was restored.") from error
            return self.load(store)

    def profile_command(self, command, request):
        name = profile_name(request)
        if command in ("profile-load", "profile-export"):
            store = self.profiles()
            config = self.profile_config(store, name)
            if command == "profile-load":
                return {**self.profile_list(store), **self.config_view(config)}
            path = external_path(request)
            if not path.parent.is_dir():
                raise WidgetError(f"The export directory {path.parent} does not exist.")
            if path.resolve() in (self.profile_file.resolve(), self.daemon.config.resolve()):
                raise WidgetError("Select a separate file for the profile export.")
            atomic_write(path, json_data(config), overwrite=request.get("overwrite") is True)
            return {"path": str(path), **self.profile_list(store)}
        with file_lock(self.data / ".profiles.lock"):
            store = self.profiles()
            profiles = store["profiles"]
            target = profile_name(request, "newName") if command == "profile-duplicate" else name
            create = command in ("profile-create", "profile-import", "profile-duplicate")
            if create and target in profiles:
                raise WidgetError(f"A profile named {target!r} already exists.")
            if not create or command == "profile-duplicate":
                self.profile_config(store, name)
            if command == "profile-delete":
                del profiles[name]
                if store.get("activeProfile") == name:
                    store["activeProfile"] = None
            else:
                if command == "profile-import":
                    path = external_path(request)
                    with path.open("rb") as stream:
                        content = stream.read(MAX_INPUT + 1)
                    if len(content) > MAX_INPUT:
                        raise WidgetError("The profile file exceeds 2 MiB.")
                    config = read_object(content, str(path))
                elif command == "profile-duplicate":
                    config = self.profile_config(store, name)
                elif command == "profile-save" or (
                    command == "profile-create" and ("config" in request or "configText" in request)
                ):
                    config = config_field(request)
                else:
                    config = {}
                if command != "profile-duplicate":
                    with staged(self.profile_file, json_data(config)) as candidate:
                        self.daemon.validate(candidate)
                view = self.config_view(config)
                profiles[target] = config
            atomic_write(self.profile_file, json_data(store))
            return {
                **self.profile_list(store),
                **(view if command != "profile-delete" else {}),
            }


PROFILE_COMMANDS = (
    "profile-load", "profile-create", "profile-save", "profile-duplicate",
    "profile-reset", "profile-delete", "profile-import", "profile-export",
)


def dispatch(command, request):
    if command == "paths":
        return {key: str(path) if path is not None else None for key, path in widget_paths().items()}
    if command == "state":
        return state()
    widget = Widget()
    if command == "load":
        return widget.load()
    if command == "apply":
        return widget.apply(request)
    if command == "preview":
        return widget.config_view(config_field(request))
    return widget.profile_command(command, request)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=("paths", "state", "load", "preview", "apply", *PROFILE_COMMANDS))
    parser.add_argument("request", nargs="?", default="{}", help="JSON object. Use - to read standard input.")
    args = parser.parse_args()
    try:
        content = sys.stdin.buffer.read(MAX_INPUT + 1) if args.request == "-" else args.request
        if len(content) > MAX_INPUT:
            raise WidgetError("The request exceeds 2 MiB.")
        response = dispatch(args.command, read_object(content, "Request"))
        print(json_text({"ok": True, **response}))
    except (WidgetError, OSError, ValueError, TypeError) as error:
        # Keep operation failures on stdout so callers can display the same JSON envelope.
        print(json_text({"ok": False, "error": str(error)}))
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
