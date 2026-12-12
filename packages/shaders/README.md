# Fireplace visualizer

`fireplace.frag.glsl` is a warm, audio-reactive procedural fire for Kodi's
**visualization.shadertoy** add-on — it plays full-screen while a music playlist
runs (made for the "Christmas (No Mariah)" Jellyfin playlist).

Wiring (in `configuration.nix`):
- `visualization-shadertoy` added to the Kodi add-on set.
- `kodiSettingsGuard` pins `musicplayer.visualisation = visualization.shadertoy`
  so the fire is the active music visualization. Remove that pin to go back to
  the spectrum bars.

After deploy, on the TV: play music, then open the visualization settings and
point Shadertoy at this shader (user preset / local GLSL), or use the add-on's
online mode with an equivalent fire shader from shadertoy.com. Swap the shader
here if a different fire looks better on the panel.
