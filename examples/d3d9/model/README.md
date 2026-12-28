# Rebuilding the D3D9 shaders

The viewer embeds compiled shaders. If you edit the HLSL, run FXC from the Windows SDK in this directory and rebuild the viewer.

```bat
fxc /T vs_3_0 /E main /Fo quad.vs quad.vert.hlsl
fxc /T ps_3_0 /E main /Fo quad.ps quad.frag.hlsl
```
