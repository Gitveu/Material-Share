{
  lib,
  stdenv,
  fetchurl,
  autoPatchelfHook,
  copyDesktopItems,
  makeDesktopItem,
  wrapGAppsHook3,
  glib,
  gsettings-desktop-schemas,
  gtk3,
  libayatana-appindicator,
  libdbusmenu-gtk3,
  libepoxy,
  libnotify,
  libx11,
  xdg-utils,
  zlib,
}:
let
  source = lib.importJSON ./source.json;
in
stdenv.mkDerivation (finalAttrs: {
  pname = "material-share";
  inherit (source) version;

  src = fetchurl {
    url = "https://github.com/${source.owner}/${source.repo}/releases/download/${source.tag or "v${finalAttrs.version}"}/MaterialShare-Linux-x64.tar.gz";
    inherit (source) hash;
  };

  nativeBuildInputs = [
    autoPatchelfHook
    copyDesktopItems
    wrapGAppsHook3
  ];

  buildInputs = [
    gsettings-desktop-schemas
    gtk3
    libayatana-appindicator
    libdbusmenu-gtk3
    libepoxy
    libnotify
    libx11
    stdenv.cc.cc.lib
    zlib
  ];

  dontBuild = true;
  dontStrip = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib/material-share $out/bin
    cp -r . $out/lib/material-share
    rm -f $out/lib/material-share/install.sh
    chmod 0755 $out/lib/material-share/material_share
    ln -s $out/lib/material-share/material_share $out/bin/material-share
    for name in material-share dev.materialshare.app; do
      install -Dm644 app_icon.png \
        $out/share/icons/hicolor/512x512/apps/$name.png
    done
    runHook postInstall
  '';

  preFixup = ''
    gappsWrapperArgs+=(
      --suffix PATH : ${
        lib.makeBinPath [
          glib
          xdg-utils
        ]
      }
    )
  '';

  desktopItems = [
    (makeDesktopItem {
      name = "material-share";
      desktopName = "Material Share";
      comment = "Cross-platform Quick Share client with Material 3 Expressive UI";
      exec = "material-share %F";
      icon = "material-share";
      categories = [
        "Network"
        "Utility"
        "FileTransfer"
      ];
      startupWMClass = "dev.materialshare.app";
    })
    (makeDesktopItem {
      name = "dev.materialshare.app";
      desktopName = "Material Share";
      exec = "material-share %F";
      icon = "material-share";
      noDisplay = true;
    })
  ];

  meta = {
    description = "Cross-platform Quick Share client with Material 3 Expressive UI";
    homepage = "https://github.com/${source.owner}/${source.repo}";
    changelog = "https://github.com/${source.owner}/${source.repo}/releases/tag/v${finalAttrs.version}";
    license = lib.licenses.agpl3Only;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    mainProgram = "material-share";
    platforms = [ "x86_64-linux" ];
  };
})
