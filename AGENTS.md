<!-- project-layout:begin -->
## Project layout v2 · noctalia-legion-desktop-input

Keep source, tests, small fixtures, migrations, public configuration defaults, flake.nix and lockfiles in Git. A clean checkout must be replaceable without losing user data. Keep secrets, live databases, uploads, private datasets and backups outside the checkout and Nix store.

Resolve absolute paths at runtime. Use `APP_DATA_DIR` as the complete instance path. Otherwise append the project ID to the first nonempty root among `PROJECT_DATA_HOME`, `XDG_DATA_HOME` and `$HOME/.local/share`. Keep personal paths in the user environment. No Home Manager setup is required.

| Variable | Default | Contents |
| --- | --- | --- |
| `APP_DATA_DIR` | `${PROJECT_DATA_HOME:-${XDG_DATA_HOME:-$HOME/.local/share}}/noctalia-legion-desktop-input` | Durable databases, uploads, datasets and valuable exports |
| `APP_CONFIG_DIR` | `${XDG_CONFIG_HOME:-$HOME/.config}/noctalia-legion-desktop-input` | User-specific settings |
| `APP_STATE_DIR` | `${XDG_STATE_HOME:-$HOME/.local/state}/noctalia-legion-desktop-input` | History, logs and resumable sessions |
| `APP_CACHE_DIR` | `${XDG_CACHE_HOME:-$HOME/.cache}/noctalia-legion-desktop-input` | Only reproducible downloads and outputs |
| `APP_RUNTIME_DIR` | `$XDG_RUNTIME_DIR/noctalia-legion-desktop-input` when available | Sockets and locks valid for this session |

Create private directories on demand. Treat user-created state as durable. Use isolated temporary roots for tests and concurrent instances. Keep generated build products ignored. Use `~/worktrees/noctalia-legion-desktop-input/` for additional checkouts, `~/archive/` for retained inactive work and `~/scratch/` for disposable experiments. Keep editable personal documents with their assets. For system deployments prefer systemd-managed `/var/lib/noctalia-legion-desktop-input` or explicit `/srv/noctalia-legion-desktop-input` container mounts.

Declare all build, runtime, test and development dependencies in the locked flake. Keep `nix develop`, `nix build`, `nix flake check`, `nix run .` and applicable named apps working from a fresh checkout. Document unavoidable host requirements, backup paths, consistent database export and restore steps. Keep project-specific instructions outside this managed block. Upgrade `.project-layout.json` through project-refactor.
<!-- project-layout:end -->

## Build and test

- Run `nix build`, `nix flake check` and `nix run . -- paths` from a fresh checkout. The `inputplumber` package builds and tests the extended adapter from the pinned upstream commit.
- Inside `nix develop`, run `PYTHONPATH=legion-desktop-input python3 -B -m unittest discover -s tests -v`. Use `noctalia plugins lint ./legion-desktop-input` with Noctalia 5.8 for native plugin linting.
- Keep live profiles and adapter settings outside the checkout. Back up profiles with the panel's Export action and back up the active adapter JSON separately. Restore a profile with Import, inspect the bindings, and apply it intentionally.
