{
  description = "nolifebar status bar";

  inputs = {
    nixpkgs = {
      url =
        "github:NixOS/nixpkgs/51063ed4"; # temporary pin nixos-23.11 because of cava segfault
    };
    # Update with `nix flake update dzen2`
    dzen2 = {
      url = "github:osv/dzen";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, dzen2, ... }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];

      myDzen2Fork = pkgs: dzen2.packages.${pkgs.system}.default;

      lemonbarXft = pkgs: pkgs.lemonbar-xft.overrideAttrs (old: {
        patches = (old.patches or [ ]) ++ [ ./nix/lemonbar-xft-emoji.patch ];
      });

    in rec {
      defaultOptions = {
        useOSVDzen2Fork = true; # The original dzen2 is too slow and does not support enough large pipe data.
        useLemonbar = true;
        useCava = true;
        usePulseaudio = true;
        useWirelessTools = true;
      };

      # Function to create packages with options
      packageWithOptions = { options ? { } }:
        builtins.listToAttrs (map (system: {
          name = system;
          value = let
            pkgs = import nixpkgs { inherit system; };
            lib = pkgs.lib;
            actualOptions = lib.recursiveUpdate defaultOptions options;
            runtimeDeps = with pkgs;
              [
                bash
                gawk
                procps # ps
                util-linux # setsid, lscpu
                xkb-switch
                xdotool
                xorg.xprop
              ]
              ++ lib.optional actualOptions.useOSVDzen2Fork (myDzen2Fork pkgs)
              ++ lib.optionals actualOptions.useLemonbar [ (lemonbarXft pkgs) coreutils ]
              ++ lib.optional actualOptions.useCava cava
              ++ lib.optional actualOptions.usePulseaudio pulseaudio
              ++ lib.optional actualOptions.useWirelessTools wirelesstools;
          in pkgs.stdenv.mkDerivation rec {
            pname = "nolifebar";
            version = "1.0";

            src = self;

            nativeBuildInputs =
              [ pkgs.autoreconfHook pkgs.pkg-config pkgs.makeWrapper ];

            buildInputs = with pkgs;
              [
                autoconf
                automake
                gcc

                xorg.libX11.dev
                xorg.libXft
                xorg.libxcb.dev
                xorg.xcbutil.dev
                xorg.xcbutilwm.dev
              ]
              ++ lib.optional actualOptions.usePulseaudio libpulseaudio.dev;

            preConfigure = ''
              autoreconf -vfi
            '';

            postInstall = ''
              for program in nolifebar-start nolifebar-help; do
                wrapProgram $out/bin/$program \
                  --prefix PATH : ${lib.makeBinPath runtimeDeps} \
                  --suffix PATH : ${lib.makeBinPath [ pkgs.iputils ]} # the system ping may have extra privileges
              done
            '';

            meta = with pkgs.lib; {
              description =
                "A Unix way and easy-to-use tool for generating status bars (dzen2, lemonbar) ";
              license = licenses.wtfpl;
              homepage = "https://github.com/osv/nolifebar";
              platforms = platforms.unix;
            };
          };
        }) systems);

      # Define packages as attribute sets containing derivations
      packages = builtins.listToAttrs (map (system: {
        name = system;
        value = {
          default = (packageWithOptions { }).${system};
          # Expose packageWithOptions for custom options. `nix flake check`
          # accepts only derivations here, so it is the default package that can
          # also be called: packageWithOptions { options = { ... }; }
          packageWithOptions = (packageWithOptions { }).${system} // {
            __functor = _: packageWithOptions;
          };
        };
      }) systems);

      # Screenshots of the installed panel, see test/README.md. Pinned fonts and
      # tools make the pictures comparable between machines.
      visualTestEnv = system:
        let
          pkgs = import nixpkgs { inherit system; };
          # Not makeFontsConf: it includes the host's /etc/fonts and the user's
          # settings, so pictures would depend on the machine.
          fontsConf = pkgs.writeText "nolifebar-visual-fonts.conf" ''
            <?xml version="1.0"?>
            <!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
            <fontconfig>
              <dir>${pkgs.terminus_font}</dir>
              <dir>${pkgs.noto-fonts}</dir>
              <dir>${pkgs.noto-fonts-emoji}</dir>
              <!-- Scales colour emoji down to the text size. -->
              <include>${pkgs.fontconfig.out}/etc/fonts/conf.d/10-scale-bitmap-fonts.conf</include>
              <cachedir prefix="xdg">fontconfig</cachedir>
            </fontconfig>
          '';
        in {
          inherit pkgs;
          setup = ''
            export PATH=${
              pkgs.lib.makeBinPath (with pkgs; [
                bash
                coreutils
                gawk
                gnugrep
                gnused
                imagemagick
                iputils
                xdotool
                (lemonbarXft pkgs)
                xorg.xorgserver
                (myDzen2Fork pkgs)
              ])
            }:$PATH
            export LC_ALL=C.UTF-8
            export FONTCONFIG_FILE=${fontsConf}
            export NOLIFEBAR_START=${
              packages.${system}.default
            }/bin/nolifebar-start
          '';
        };

      # The expected pictures are verified on x86_64 only.
      checks.x86_64-linux.visual = let env = visualTestEnv "x86_64-linux";
      in env.pkgs.runCommand "nolifebar-visual-test" { } ''
        ${env.setup}
        export HOME=$TMPDIR XDG_CACHE_HOME=$TMPDIR/cache VISUAL_RESULTS=$TMPDIR/results
        bash ${self}/test/visual/run.bash check
        touch $out
      '';

      # Set the default package for the current system
      defaultPackage =
        builtins.mapAttrs (system: pkgSet: pkgSet.default) packages;

      # Add the apps attribute
      apps = builtins.listToAttrs (map (system: {
        name = system;
        value = {
          nolifebar-start = {
            type = "app";
            program = "${packages.${system}.default}/bin/nolifebar-start";
          };
          # Run from the checkout: nix run .#test-visual -- [check|update] [scenario...]
          test-visual = {
            type = "app";
            program = let env = visualTestEnv system;
            in toString (env.pkgs.writeShellScript "nolifebar-test-visual" ''
              ${env.setup}
              [ -f test/visual/run.bash ] || { echo 'Run from the nolifebar checkout' >&2; exit 2; }
              exec bash test/visual/run.bash "$@"
            '');
          };
        };
      }) systems);

      devShell = builtins.listToAttrs (map (system: {
        name = system;
        value = let pkgs = import nixpkgs { inherit system; };
        in pkgs.mkShell {
          buildInputs = with pkgs; [
            autoconf
            automake
            gcc

            xorg.libX11.dev
            xorg.libXft
            xorg.libxcb.dev
            xorg.xcbutil.dev
            xorg.xcbutilwm.dev
            libpulseaudio.dev

            pkg-config

            # Runtimes for plugins
            imagemagick         # ua alert plugin
            xkb-switch
            cava
            xdotool
            (lemonbarXft pkgs)
            pulseaudio # pactl
            wirelesstools # iwgetid, iwevent
            xorg.xprop          # xmonad plugin
            iputils             # ping
            procps              # ps
            util-linux          # setsid, lscpu

            # Developer tools, not needed for the build or `make test`
            python3             # test/visual/cava-samples.py
            strace              # test/perf-module-broker.bash
            xorg.xorgserver     # Xvfb for test/perf-memory.bash
            valgrind

            (myDzen2Fork pkgs) # Include the overridden dzen2 in the devShell
          ];

          shellHook = ''
            echo "!! Entering the nolifebar development shell"
          '';
        };
      }) systems);
    };
}
