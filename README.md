# Karuto for Linux

Karuto is a local-first capture utility for Wayland. Capture and annotate screenshots, record your screen, and stitch scrolling captures. The native Rust app uses Rune and follows the active Omarchy palette.

![Karuto's Linux picker showing an adjustable area, annotation tools, and the capture toolbar](linux/assets/screenshots/area-picker.png)

## Install and run

Download the Arch package from the [Linux 0.2.0 release](https://github.com/rayhagimoto/karuto/releases/tag/linux-v0.2.0).

```sh
sudo pacman -U ./karuto-0.2.0-1-x86_64.pkg.tar.zst
karuto capture
```

Open **Karuto** from the app launcher to use the picker. The [Linux guide](linux/README.md) covers building from source, Hyprland shortcuts, annotations, scrolling capture, and the command line.

## Screen recording

Record at native dimensions and choose 30, 60, or 120 fps. The **Quality** button cycles through Balanced, Larger file, Native, and Smaller file. The live recording bar offers separate controls for system audio, microphone, and cursor capture.

![Karuto's Linux recording bar above the selected area](linux/assets/screenshots/recording-controls.png)

After stopping, use the preview to play the recording, show it in its folder, or move it to Trash.

![Karuto's Linux recording preview with a video thumbnail and Play and Trash controls](linux/assets/screenshots/recording-preview.png)

## More information

See the [changelog](CHANGELOG.md) for release notes and the [macOS README on main](https://github.com/rayhagimoto/karuto/blob/main/README.md) for the Mac app.

## Credits

Thanks to Alejandro Sirgo Rica and the contributors who build and maintain [Flameshot](https://github.com/flameshot-org/flameshot). Its capture overlay inspired Karuto’s annotation palette, mosaic tool, and shortcuts for copying or saving a selection.

Karuto’s numbered-circle tool adapts the circle and pointer geometry from Flameshot’s [CircleCountTool](https://github.com/flameshot-org/flameshot/blob/dcc3bd3175495e04832c4aac0868f1dd15aba2ca/src/tools/circlecount/circlecounttool.cpp). The app includes the [attribution notice](Resources/Licenses/Flameshot.txt) and [GPL license](Resources/Licenses/Flameshot-GPL-3.0.txt).

The Karuto icon and wordmark were generated independently with ChatGPT, without using external artwork as a reference.

## License

You may use Karuto at home or at work, modify it, and redistribute it under the [GNU General Public License](LICENSE), version 3 or, at your option, any later version (`GPL-3.0-or-later`). You may give away or sell copies. If you distribute a compiled app, you must make its corresponding source, including any changes you made, available to recipients under the GPL.

Karuto is provided as-is, without warranty to the extent permitted by law. Support, updates, and review of contributions are at the maintainers’ discretion.
