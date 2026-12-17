#include <windows.h>
#include <dxgi.h>
#include <d3d11.h>
#include <cstdio>
int main() {
  ID3D11Device *dev = nullptr;
  ID3D11DeviceContext *ctx = nullptr;
  D3D_FEATURE_LEVEL fl = D3D_FEATURE_LEVEL_10_0;
  HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, 0, nullptr, 0,
                                 D3D11_SDK_VERSION, &dev, &fl, &ctx);
  printf("i386 WoW64 D3D11CreateDevice: hr=0x%08lx FL=0x%x\n", (unsigned long)hr, (unsigned)fl);
  if (FAILED(hr)) return 1;
  ctx->Release(); dev->Release();
  return 0;
}
