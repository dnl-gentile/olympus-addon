OLYMPUS FX LAB 1.1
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

OLYMPUS INTERFACE STUDIO
Install the matching version of Olympus to edit its live interface. Type /fxlab interface, or
click Interface studio in either FX Lab window. On the first connection, choose Yes for
Olympus FX Lab in /oly privacy, then reopen the studio. Use a mouse outside combat.

1. Click Open Olympus. Open the page or Arena view you want to design, then Refresh tree.
   Search by name or ID, or click Pick on screen and click an Olympus element. The smallest
   visible rectangle under the pointer wins. The tree also selects covered elements. Click a
   selected parent again to fold or unfold its children. Scroll or page through the tree.
2. Drag the gold outline to move the selected element. Drag the + corner to resize.
   Grid cycles between 1, 4 and 8 units. Align left lines up the left edge with the parent.
   Deselect to use the underlying Olympus controls again.
3. Enter exact offsets, dimensions, opacity, native font face, size, flags, RGBA, draw layer, blend mode
   or artwork where offered. Positive X goes right and positive Y goes up. Press Enter to
   preview. RGBA uses four comma-separated numbers from 0 to 1. Font flags accept OUTLINE,
   THICKOUTLINE, MONOCHROME or a blank value. Native font faces use Fonts\\<name>.ttf or .otf.
4. Select a texture and choose Native artwork. Search the built-in Olympus/Arena artwork and
   assets reported by the open pages. To use other client art, enter an exact atlas name,
   native Interface path or numeric file ID in the inspector. Availability depends on the client.
5. Edits change the local preview. Undo/Redo steps through edits. Reset element or Reset all
   previews the original layout. Save layout commits the preview on this client. Cancel edits,
   closing the studio, or switching input mode discards the preview. Combat parks the editor.
   Preview-only elements are labelled when selected and must be reset before saving.
6. Copy profile gives you portable plain text. On another client, open the corresponding pages,
   Paste profile, and Preview profile. Save layout when satisfied. These files contain visual
   properties and element IDs. The studio does not send designs to other players.
