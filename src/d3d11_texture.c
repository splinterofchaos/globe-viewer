// A Direct3D 11 texture of 16-bit values with a mipmap chain, made outside
// sokol so that it can be filled a band of rows at a time: handing all of
// a large texture to the driver in one call stalls a frame, wherever the
// call is made from (the driver holds its lock for the length of the copy).
// sokol adopts the texture once it is full (sg_image_desc.d3d11_texture).
#define COBJMACROS
#include <d3d11.h>
#include <stdint.h>

// An empty ID3D11Texture2D, which the caller releases with
// globe_d3d11_release, or null.
void *globe_d3d11_r16_texture(void *device, uint32_t width, uint32_t height, uint32_t num_levels) {
    D3D11_TEXTURE2D_DESC desc = {0};
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = num_levels;
    desc.ArraySize = 1;
    desc.Format = DXGI_FORMAT_R16_UNORM;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    ID3D11Texture2D *texture = 0;
    if (FAILED(ID3D11Device_CreateTexture2D((ID3D11Device *)device, &desc, 0, &texture))) return 0;
    return texture;
}

// Copies `rows` rows of `width` pixels into a level of the texture, from
// row `y` down. On the thread that draws only: `context` is the immediate one.
void globe_d3d11_write_rows(void *context, void *texture, uint32_t level, uint32_t y, uint32_t rows, uint32_t width, const uint16_t *pixels) {
    D3D11_BOX box = {0, y, 0, width, y + rows, 1};
    ID3D11DeviceContext_UpdateSubresource((ID3D11DeviceContext *)context, (ID3D11Resource *)texture, level, &box, pixels, width * 2, 0);
}

void globe_d3d11_release(void *texture) {
    ID3D11Texture2D_Release((ID3D11Texture2D *)texture);
}
