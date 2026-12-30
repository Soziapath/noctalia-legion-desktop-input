# Noctalia Legion Desktop Input

A gamepad widget and configuration panel for Noctalia 5.8 and the [Legion Desktop Input](https://github.com/Soziapath/legion-desktop-input) daemon's InputPlumber backend. Click the gamepad in the bar to tune sticks, edit button mappings, or switch profiles.

## Install the widget

Install Python 3.11 or newer on the Noctalia process's PATH for a Git-source install. In a running Noctalia session, run:

```sh
noctalia msg plugins source add legion-input git https://github.com/Soziapath/noctalia-legion-desktop-input
noctalia msg plugins enable soziapath/legion-desktop-input
```

In Noctalia's bar settings add **Legion Desktop Input**, or configure a widget with type `soziapath/legion-desktop-input:controller`. You can also open the panel with `noctalia msg panel-open soziapath/legion-desktop-input:settings`.

For a Nix-managed installation, build the package and add its `share/noctalia/plugins` directory as a Noctalia path source. The package includes a Python launcher beside the plugin manifest. With this repository assigned to the flake input `legion-widget`, the Home Manager settings are:

```nix
{ inputs, pkgs, ... }:
let
  widget = inputs.legion-widget.packages.${pkgs.stdenv.hostPlatform.system}.default;
in {
  programs.noctalia.settings = {
    plugins.enabled = [ "soziapath/legion-desktop-input" ];
    plugins.source = [{
      name = "legion-input";
      kind = "path";
      location = "${widget}/share/noctalia/plugins";
      enabled = true;
    }];
    widget.legion-input.type = "soziapath/legion-desktop-input:controller";
  };
}
```

Add `legion-input` to the desired bar section, keeping the existing widget list entries. The [Noctalia plugin guide](https://docs.noctalia.dev/noctalia/v5.8.0/plugins/) covers both install methods.

## Configure the adapter

The active `legion-desktop-input.service` needs the InputPlumber variant of the daemon, access to the virtual Xbox Elite controller and `/dev/uinput`, and the usual Niri session environment. Native touchpad handling remains part of the compositor's libinput setup.

With the upstream adapter's Nix module, use `services.legion-desktop-input.backend = "inputplumber";` and set `services.legion-desktop-input.settings = {};` so it discovers the writable user configuration. Before changing an existing unit, use `systemctl --user cat legion-desktop-input.service` to identify its seed JSON. Copy the seed to `${XDG_CONFIG_HOME:-$HOME/.config}/legion-desktop-input/config.json` if you have no user config yet. Validate the copy with `legion-desktop-input --config FILE --check` using the executable from the unit. On a custom user unit, remove the old immutable `--config` argument, or move it to `--fallback-config` on the extended adapter to seed initial settings. Reload the user unit after changing its definition, and restart it once to adopt the new command.

This flake's `packages.<system>.inputplumber` builds the extended adapter from the pinned upstream InputPlumber commit and `backend.patch`. With the upstream Nix module, set `services.legion-desktop-input.package` to that output. It adds independent stick deadzones, curve exponents and inversion, acknowledged live reload, and structured input telemetry. The widget can use the current upstream InputPlumber adapter for profiles, mappings and global curve settings, with a service restart on Apply. Per-stick curve settings and live stick positions are available with the extended adapter.

## Tune and back up your controls

- Create a named profile for a new setup or duplicate one as a starting point. Export profiles as JSON and import them into another session. Reset a draft to the adapter's built-in defaults.
- Tune both sticks, preview their response curves, and set signed relative-axis sensitivity, directional thresholds and repeat rates by layer. The panel groups Desktop, Window (Y1) and Workspace (Y2) bindings. Bind keys, mouse buttons, command aliases, or Niri actions, and edit combos.
- Save a draft to keep it for later. Apply validates the exact candidate with the service's adapter executable, writes it atomically, and activates it. If activation fails, the helper restores the previous file and reactivates the previous config.
- Imported profiles can include command bindings. Review them before applying. Export each profile you want to restore and keep a copy of the active daemon JSON. Restore via Import, inspect the settings, and Apply the desired profile.

The default profile data directory is `${XDG_DATA_HOME:-$HOME/.local/share}/noctalia-legion-desktop-input`. `PROJECT_DATA_HOME` can select a shared project-data root, and `APP_DATA_DIR` can select an absolute instance path. The adapter JSON stays in its own config directory. Use `nix run . -- paths` to print the resolved locations.

## Develop

```sh
nix develop
nix build
nix flake check
nix run .#test
nix run . -- paths
noctalia plugins lint ./legion-desktop-input
```

The flake packages both the widget and the extended daemon for `x86_64-linux` and `aarch64-linux`. The Linux session prerequisites apply to both. See the [Noctalia publishing and local development guide](https://docs.noctalia.dev/noctalia/v5.8.0/plugins/development/workflow/) for testing a checkout as a path source.
