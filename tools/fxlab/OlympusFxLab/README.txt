OLYMPUS FX LAB 1.0
A sandbox for the shadow target effect. Every value has a slider or a field, the result shows
live in game, and Export gives you the numbers to send back.

INSTALL
Unzip so the folder OlympusFxLab sits in the Interface\AddOns folder of your WoW: Forever
client, next to Olympus. It works on its own, with or without Olympus, and sends nothing to
anyone.

USE
- Type /fxlab (or /olyfx) to open the lab.
- Target anyone, yourself included, and tick "Keep art on target". The effect then sits on your
  target frame and follows every change you make.
- "Play effect" shows it the way it fires in game: art and message for "Shown for" seconds.
- Tick "Keep message on screen" to keep the message box up while you tune it.
- Sliders: drag them. Fields: type a number and press Enter. Esc or clicking away puts the old
  value back. Typed numbers may go past the ends of a slider.
- Colours: R, G, B and A each run from 0 to 1. A is the opacity.
- The window's top-left corner previews the target frame's art with your own portrait.
- Values are saved between sessions. "Reset all" (click it twice) brings back the shipped values.

SEND IT BACK
Press Export, then Ctrl+A and Ctrl+C in the box, and paste it to Daniel on Discord.
Import does the reverse: paste an export into it and press Apply.

WHAT EACH PART IS
Target frame art: two copies of the winged border drawn over the target frame.
  - Dark layer: the base.
  - Light layer: drawn on top. "Glows" uses additive blending, which lightens what is under it.
  - Atlas: the game art used for both layers. Any atlas name of the client can be tried.
  - Offset X/Y: moves the art from the target frame's top-right corner.
  - Scale: an extra knob the lab adds. The shipped effect uses 1.
Portrait shade: the dark disc over the target's portrait (size, position, colour, black and
  white, round mask).
Message box: the box in the middle of the screen, with the caption and a location line below
  it (by default the target's map and coordinates).

NOTES
- The caption is only a placeholder here. The real text is not part of the lab.
- With the gamepad UI on, the overlay pauses, the same as in Olympus.
- With another unit-frame addon (ElvUI and similar), the effect cannot show on that addon's
  frames.

PANEL DESIGNER
Open /fxlab panels, or click Panel designer in /fxlab. The canvas uses a fixed 760 x 480 logical
coordinate system and the editor scales to the screen. Its starter layout has three editable
layers. The draft is local to this installation, separate from the effect settings.

1. Add a panel, text, button, texture or atlas. Click the layer, or use Previous and Next to
   select entirely covered layers. Backward and Forward change the drawing order.
2. Drag the layer to move it, or drag the little + on its lower-right corner to resize it.
   Left, Top, Width and Height accept exact integers within the canvas. Press Enter to apply
   each property or Escape to restore its value. Duplicate makes an independent layer.
3. Edit a caption, an atlas name, or a native Interface texture path or numeric file ID in the
   Text / native art field. Click Style to cycle the available borders, fonts, buttons or
   desaturation. Button layers are visual mockups.
4. Click Export, select all and copy the complete text. Send it as a text file for larger
   designs. Import and Apply layout replace the canvas only after every layer validates.
   Close the import box to cancel. Up to 48 layers and 512 bytes per label/art name.
5. Close the editor with the X. /reload and reopen it to continue. Switching to gamepad UI
   closes the editor; return to mouse and keyboard and reopen it to resume.
