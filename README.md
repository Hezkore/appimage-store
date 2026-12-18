<p align="center">
  <img src="./data/icons/se.hezkore.AppImageStore.svg" alt="AppImage Store logo" width="128" height="128">
</p>

<h1 align="center">AppImage Store</h1>
<p align="center">A desktop app store for the <a href="https://appimage.github.io">AppImage catalog</a> on Linux.<br>
Goes great with <a href="https://github.com/Hezkore/appimage-installer">AppImage Installer</a>!</p>

<p align="center">
  <a href="https://www.gtk.org">
    <img src="https://img.shields.io/badge/Toolkit-GTK%204-4a86cf" alt="GTK 4">
  </a>
  <a href="https://appimage.org">
    <img src="https://img.shields.io/badge/Platform-Linux-ffbc00" alt="Linux">
  </a>
  <a href="https://www.buymeacoffee.com/hezkore">
    <img src="https://img.shields.io/badge/Buy%20Me%20a%20Coffee-Donate-ffdd00?logo=buymeacoffee&logoColor=white" alt="Donate">
  </a>
</p>

<p align="center">
  <a href="https://github.com/Hezkore/appimage-store/releases/latest"><b>Download Here!</b></a>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./demo1_dark.png">
    <source media="(prefers-color-scheme: light)" srcset="./demo1_light.png">
    <img src="./demo1_dark.png" alt="AppImage Store showing the Games shelf">
  </picture>
</p>

## Why

[AppImages](https://appimage.org/) are single files that run on most Linux systems, but finding them is a hassle!\
AppImage Store brings the [AppImage catalog](https://appimage.github.io) to your desktop.\
For each app it finds the newest AppImage for your computer in the project's releases, downloads it and hands it to your AppImage installer.

## Install

Download the AppImage from the [latest release](https://github.com/Hezkore/appimage-store/releases/latest) and open it with [AppImage Installer](https://github.com/Hezkore/appimage-installer).\
Or make it executable and run it:

```sh
chmod +x AppImage-Store-*.AppImage
./AppImage-Store-*.AppImage
```

## Building

[LDC](https://github.com/ldc-developers/ldc) and [DUB](https://dub.pm), with GTK 4, libadwaita, libsoup 3 and librsvg.\
On [openSUSE](https://www.opensuse.org/) these come from `sudo zypper install ldc dub libadwaita-1-0 libsoup-3_0-0 librsvg-2-2`.

Steps:
 1. Clone using `git clone https://github.com/Hezkore/appimage-store`
 2. Run `./build.sh` to build and start the store, or `./build.sh --appimage` to build the AppImage
