# Standalone Olympus FX Lab

The installable addon lives in [OlympusFxLab](OlympusFxLab). Its [player guide](OlympusFxLab/README.txt) covers the effect tuner and panel designer.

From the Olympus repository root, run the offline checks:

```sh
luajit tools/fxlab/tests/run.lua
```

To create a standalone archive, run these commands from the repository root. Choose a fresh output filename for each package so an older ZIP cannot contribute stale entries.

```sh
(cd tools/fxlab && zip -X /tmp/OlympusFxLab-panels.zip OlympusFxLab/*.lua OlympusFxLab/*.toc OlympusFxLab/README.txt)
unzip -l /tmp/OlympusFxLab-panels.zip
```

The ZIP contains one folder with the three Lua modules, the TOC and the player guide. Install it next to Olympus in the client's Interface/AddOns directory.

## In-client checks still required

1. On WoW: Forever with the mouse interface, open both the Panel designer button and `/fxlab panels`. At the normal UI scale and a second scale, confirm the canvas fits and the pointer stays over the dragged layer and resize corner.
2. Add each layer type. Verify the native panel borders, button art, fonts, muted texture, default icon and winged atlas. Change the icon and atlas. Overlay two layers, select the covered one with Previous or Next, and change its drawing order.
3. Edit a caption containing accents and a percent sign. Export it, remove a layer, import the copied text, and compare geometry, order, style and text. Try an invalid layout and verify the current design survives. Reload and confirm the draft and original effect tuner settings survive.
4. Open the designer, switch to gamepad UI and check it closes. At gamepad login check the command opens no editor. Return to mouse mode and reopen the previous draft.
