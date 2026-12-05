# README images

Run this command from the repository root to regenerate both hero images:

```sh
uv run Scripts/generate-hero.py
```

`wordmark.svg` contains the lettering paths from the original Illustrator export,
with a corrected curve on the P to remove a spur.
The service icons are the same SVG files used in the README table.
The generated images embed these paths and need no fonts or external images.

The icon centers follow a circular arc.
On a circle, arc length equals radius times angle in radians,
so equal angle steps give equal spacing along the curve.
The script calculates each center with `x = width / 2 + radius * sin(angle)`
and `y = arc_top + radius * (1 - cos(angle))`.
The icons stay upright.

The hero icons are ordered by hue, from red through green and blue to purple.
The README table stays in alphabetical order.
To add or reorder icons, edit `SERVICES` in the script.
Each entry contains the asset name and its background color for dark mode.
The light mode color comes from the asset.
Adjust `ICON_SIZE`, `RADIUS`, `ARC_TOP`, and `SWEEP` to change the layout.
If more icons make the arc too crowded, reduce `ICON_SIZE` or increase `SWEEP`.
Regenerate and check both images after changes.


## Screenshots

Run this command from the repository root
to write screenshots of iMCP's windows, with invented data, to a directory:

```sh
Scripts/screenshots.sh "$(mktemp -d)"
```

The script builds the Debug configuration
and starts the app with `--screenshots <directory>`.
In that mode, the app doesn't start its server or its services,
and doesn't read or change your settings, folders, calendars, or trusted clients.
It shows each window with the data in `App/Screenshots/Fixtures.swift`
and writes it to a PNG file,
in light and dark appearance, at 2x, without the window's shadow.
The file names say what each image shows,
such as `settings-calendar-light.png` and `approval-unverified-client-dark.png`.

The images show the menu bar panel, Settings, the connection requests,
and the Send Message confirmation.
`menu-first-launch` shows the panel as it first opens, with only Maps on,
and `menu-all-services` shows it with every service on.
The panel's window belongs to its menu bar icon,
so the mode shows the panel's view in a borderless window of its own,
with rounded corners and the size of the view.
The Settings images scroll the sidebar to the selected service.
The images include Weather, as a Release build does,
although a Debug build leaves Weather out of the app's own services.
The script exits with a failure status if an image is missing.
It doesn't replace the images in this directory;
copy the ones you want.

The window server captures each window with ScreenCaptureKit,
so the images have the glass sidebar and the other materials.
This needs an unlocked screen.
If capturing the app's own windows fails,
the app tries again with the Screen Recording permission
of the app that runs the command, such as Terminal,
and fails with a message if it doesn't have the permission.
It never asks for the permission.
With `--draw-in-app`, the app draws each window itself.
That works with a locked screen and without the permission,
but the sidebar is empty and the windows look inactive,
so use it only to check the content.

To add a screenshot,
add a capture to `captures` in `App/Screenshots/ScreenshotMode.swift`,
with a name that says what it shows.
Put any new data in `Fixtures.swift`.
A Settings view gets its data from `SettingsModel`,
and the menu bar panel from `MenuModel`.
`FixtureSettings` implements both with the fixtures.
To change a window after it lays out, such as to scroll it,
give the capture a `prepare` closure.
