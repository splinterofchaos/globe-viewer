// A Direct3D 11 texture with a mipmap chain, made outside sokol so that it
// can be filled a piece at a time (a band of rows, or one texture of an
// array): handing all of a large texture
// to the driver in one call stalls a frame, wherever the call is made from
// (the driver holds its lock for the length of the copy). sokol adopts the
// texture once it is full (sg_image_desc.d3d11_texture).
#define COBJMACROS
#include <d3d11.h>
#include <stdint.h>

// An empty ID3D11Texture2D of a DXGI_FORMAT, an array of `slices` textures
// with `num_levels` levels each, which the caller releases with
// globe_d3d11_release; or null.
void *globe_d3d11_texture(void *device, uint32_t format, uint32_t width, uint32_t height, uint32_t num_levels, uint32_t slices) {
    D3D11_TEXTURE2D_DESC desc = {0};
    desc.Width = width;
    desc.Height = height;
    desc.MipLevels = num_levels;
    desc.ArraySize = slices;
    desc.Format = (DXGI_FORMAT)format;
    desc.SampleDesc.Count = 1;
    desc.Usage = D3D11_USAGE_DEFAULT;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;
    ID3D11Texture2D *texture = 0;
    if (FAILED(ID3D11Device_CreateTexture2D((ID3D11Device *)device, &desc, 0, &texture))) return 0;
    return texture;
}

// Copies rows `top` up to `bottom` of a level of a slice of the texture
// (`subresource` is the level's number plus the slice's times the number
// of levels), all `width` pixels of each, from `data`, whose rows (or rows of blocks, in a block
// format) are `pitch` bytes apart. On the thread that draws only:
// `context` is the immediate one.
void globe_d3d11_write_rows(void *context, void *texture, uint32_t subresource, uint32_t top, uint32_t bottom, uint32_t width, const void *data, uint32_t pitch) {
    D3D11_BOX box = {0, top, 0, width, bottom, 1};
    ID3D11DeviceContext_UpdateSubresource((ID3D11DeviceContext *)context, (ID3D11Resource *)texture, subresource, &box, data, pitch, 0);
}

void globe_d3d11_release(void *texture) {
    ID3D11Texture2D_Release((ID3D11Texture2D *)texture);
}
