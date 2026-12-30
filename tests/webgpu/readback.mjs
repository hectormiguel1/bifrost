// Private readback for WebGPU pixel tests: 256-byte row alignment and full lifecycle.
export async function readTexture(device, texture, width, height, encoder = device.createCommandEncoder()) {
    const bytesPerRow = Math.ceil((width * 4) / 256) * 256;
    const buffer = device.createBuffer({
        size: bytesPerRow * height,
        usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ,
    });
    try {
        encoder.copyTextureToBuffer(
            { texture },
            { buffer, bytesPerRow },
            { width, height, depthOrArrayLayers: 1 },
        );
        device.queue.submit([encoder.finish()]);
        await buffer.mapAsync(GPUMapMode.READ);
        try {
            const padded = new Uint8Array(buffer.getMappedRange());
            const rowBytes = width * 4;
            if (bytesPerRow === rowBytes) return Buffer.from(padded);
            const pixels = Buffer.alloc(rowBytes * height);
            for (let y = 0; y < height; y++) {
                pixels.set(padded.subarray(y * bytesPerRow, y * bytesPerRow + rowBytes), y * rowBytes);
            }
            return pixels;
        } finally {
            buffer.unmap();
        }
    } finally {
        buffer.destroy();
    }
}
