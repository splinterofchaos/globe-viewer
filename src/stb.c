// Compiles the two single-header C libraries the app uses:
// stb_image (decoding PNG/JPEG base maps) and stb_truetype (rasterising the label font).
#define STB_IMAGE_IMPLEMENTATION
#define STBI_NO_STDIO
#define STBI_NO_HDR
#define STBI_NO_LINEAR
#include "stb_image.h"

#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"
