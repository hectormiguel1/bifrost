# Rebuilding the D3D9 shaders

The viewer embeds compiled shaders. `model.odin` loads `quad.vs` and `quad.ps` with `#load`, so keep those output names. If you edit the HLSL, run FXC from the Windows SDK in this directory. Then rebuild the viewer from the repository root using the [Windows setup instructions](../../../docs/dxvk.md#windows-and-wine).

```bat
fxc /T vs_3_0 /E main /Fo quad.vs quad.vert.hlsl
fxc /T ps_3_0 /E main /Fo quad.ps quad.frag.hlsl
```

The vertex shader reads constants `c0` to `c3` and the `POSITION0` and `NORMAL0` inputs. `model.odin` uploads the transform to register 0 as four vectors and uses FVF `0x12` (position and normal). Keep those in step with the HLSL.
