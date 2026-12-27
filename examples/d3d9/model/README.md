The checked-in shader bytecode was compiled with Microsoft's D3DCompiler 47.
To rebuild it, run the Windows SDK's FXC on Windows from this directory.

```bat
fxc /T vs_3_0 /E main /Fo quad.vs quad.vert.hlsl
fxc /T ps_3_0 /E main /Fo quad.ps quad.frag.hlsl
```

The runtime embeds the bytecode and does not load D3DCompiler.
