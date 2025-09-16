{
  description = "Dev shell with custom Notcurses build";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = { self, nixpkgs, flake-utils }:
    flake-utils.lib.eachDefaultSystem (system:
      let
        pkgs = import nixpkgs { inherit system; };

        notcursesCustom = pkgs.stdenv.mkDerivation {
          pname = "notcurses";
          version = "3.0.16";

          src = pkgs.fetchFromGitHub {
            owner = "malaow3";
            repo = "notcurses";
            rev = "dfdbc6d7dc894ddc0dcb9da28fb1a4703efadf57";
            sha256 = "sha256-RzLx48yXnIGfbdA9XZQSeQo/nREQ9SB3caedLjSBnbg=";
          };

          outputs = [
            "out"
            "dev"
          ];

          nativeBuildInputs = [
              pkgs.cmake
              pkgs.pkg-config
              pkgs.pandoc
          ];
          buildInputs = [
            pkgs.ncurses
            pkgs.libunistring
            pkgs.zlib
            pkgs.libdeflate
          ];

          cmakeFlags = [
            "-DUSE_MULTIMEDIA=none"   # disable ffmpeg
            "-DUSE_UNISTRING=ON"
            "-DUSE_PANDOC=OFF"
            "-DCMAKE_INSTALL_LIBDIR=lib"
            "-DCMAKE_INSTALL_INCLUDEDIR=include"
          ];
          postPatch = ''
            substituteInPlace tools/notcurses-core.pc.in \
              --replace '$'{prefix}/@CMAKE_INSTALL_LIBDIR@ @CMAKE_INSTALL_FULL_LIBDIR@ \
              --replace '$'{prefix}/@CMAKE_INSTALL_INCLUDEDIR@ @CMAKE_INSTALL_FULL_INCLUDEDIR@
            substituteInPlace tools/notcurses-ffi.pc.in \
              --replace '$'{prefix}/@CMAKE_INSTALL_LIBDIR@ @CMAKE_INSTALL_FULL_LIBDIR@ \
              --replace '$'{prefix}/@CMAKE_INSTALL_INCLUDEDIR@ @CMAKE_INSTALL_FULL_INCLUDEDIR@
            substituteInPlace tools/notcurses++.pc.in \
              --replace '$'{prefix}/@CMAKE_INSTALL_LIBDIR@ @CMAKE_INSTALL_FULL_LIBDIR@ \
              --replace '$'{prefix}/@CMAKE_INSTALL_INCLUDEDIR@ @CMAKE_INSTALL_FULL_INCLUDEDIR@
            substituteInPlace tools/notcurses.pc.in \
              --replace '$'{prefix}/@CMAKE_INSTALL_LIBDIR@ @CMAKE_INSTALL_FULL_LIBDIR@ \
              --replace '$'{prefix}/@CMAKE_INSTALL_INCLUDEDIR@ @CMAKE_INSTALL_FULL_INCLUDEDIR@
          '';
        };

      in {
        devShells.default = pkgs.mkShell {
          packages = [
            notcursesCustom
            pkgs.ncurses
            pkgs.pkg-config
            pkgs.libunistring
            pkgs.ffmpeg
          ];
          shellHook = ''
            export TERM=xterm-256color
            export LC_ALL=en_US.UTF-8
            export LANG=en_US.UTF-8
            export TERMINFO_DIRS=${pkgs.ncurses}/share/terminfo
            export DYLD_LIBRARY_PATH=$DYLD_LIBRARY_PATH:${notcursesCustom}/lib
          '';
        };
      }
    );
}
