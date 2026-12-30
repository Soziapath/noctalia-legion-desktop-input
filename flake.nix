{
  description = "Noctalia widget for the Legion Go desktop input adapter";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    adapter = {
      url = "github:Soziapath/legion-desktop-input/db82558edbadad40a8aed9150efd1f9010e328b6";
      flake = false;
    };
  };

  outputs = { nixpkgs, adapter, ... }:
    let
      each = nixpkgs.lib.genAttrs [ "x86_64-linux" "aarch64-linux" ];
      project = system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          plugin = "legion-desktop-input";
          helper = "legion-input-widget";
          package = pkgs.stdenvNoCC.mkDerivation {
            pname = "noctalia-legion-desktop-input";
            version = (builtins.fromTOML (builtins.readFile ./legion-desktop-input/plugin.toml)).version;
            src = ./.;
            nativeBuildInputs = [ pkgs.makeWrapper ];
            dontBuild = true;
            installPhase = ''
              runHook preInstall
              pluginRoot="$out/share/noctalia/plugins"
              mkdir -p "$out/bin" "$pluginRoot/${plugin}"
              cp -r ${plugin}/. "$pluginRoot/${plugin}/"
              cp catalog.toml "$pluginRoot/"
              makeWrapper ${pkgs.python3}/bin/python3 "$out/bin/${helper}" \
                --add-flags "-I $pluginRoot/${plugin}/legion_input_widget.py" \
                --prefix PATH : ${nixpkgs.lib.makeBinPath [ pkgs.systemd ]}
              ln -s "$out/bin/${helper}" "$pluginRoot/${plugin}/${helper}"
              runHook postInstall
            '';
            meta.mainProgram = helper;
          };
          inputplumber = pkgs.rustPlatform.buildRustPackage {
            pname = "legion-desktop-input";
            version = "0.1.0-widget.1";
            src = adapter;
            patches = [ ./backend.patch ];
            cargoLock.lockFile = "${adapter}/Cargo.lock";
            buildFeatures = [ "inputplumber" ];
            meta.mainProgram = "legion-desktop-input";
          };
          test = pkgs.runCommand "noctalia-legion-desktop-input-tests" {
            nativeBuildInputs = [ pkgs.python3 pkgs.luau ];
          } ''
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME"
            cd "$HOME"
            export PYTHONPATH=${./.}/legion-desktop-input
            python3 -B -m unittest discover -s ${./.}/tests -v
            find ${package}/share/noctalia/plugins/${plugin} -name '*.luau' \
              -exec luau-compile --null {} +
            ${package}/bin/${helper} paths
            XDG_DATA_HOME="$TMPDIR/xdg data" PROJECT_DATA_HOME="$TMPDIR/project data" \
              APP_DATA_DIR="$TMPDIR/instance data" ${package}/bin/${helper} paths
            touch "$out"
          '';
          adapterTest = pkgs.runCommand "legion-inputplumber-adapter-test" {
            nativeBuildInputs = [ pkgs.jq ];
          } ''
            export HOME="$TMPDIR/home"
            mkdir -p "$HOME"
            adapter=${inputplumber}/bin/legion-desktop-input
            "$adapter" --capabilities | jq -e \
              '.backend == "inputplumber" and .per_stick and .live_reload and .telemetry_version == 1'
            "$adapter" --defaults > defaults.json
            "$adapter" --config defaults.json --check
            touch "$out"
          '';
          app = description: program: { type = "app"; inherit program; meta = { inherit description; }; };
          realize = name: target: app name (nixpkgs.lib.getExe (pkgs.writeShellApplication {
            inherit name;
            text = "echo ${target}";
          }));
          run = app "Run the Legion Input widget helper" (nixpkgs.lib.getExe package);
        in {
          packages = { default = package; inherit inputplumber; };
          checks = { default = test; adapter = adapterTest; };
          devShells.default = pkgs.mkShell {
            packages = [ package pkgs.python3 pkgs.luau pkgs.jq pkgs.git ];
          };
          apps = {
            inherit run;
            default = run;
            build = realize "build" package;
            test = realize "test" test;
          };
        };
    in builtins.listToAttrs (map (name: {
      inherit name;
      value = each (system: (project system).${name});
    }) [ "packages" "devShells" "checks" "apps" ]);
}
