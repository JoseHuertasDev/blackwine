#include <windows.h>
#include <dxgi1_6.h>
#include <d3d11.h>
#include <d3d12.h>
#include <cstdio>
#include <cstdint>
#include <cstring>
#include "ffx_api/ffx_api.h"
#include "ffx_api/ffx_upscale.h"
#include "ffx_api/dx12/ffx_api_dx12.h"

int main() {
  printf("=== blackwine DX11/DX12/FSR3.1 x86_64 smoke ===\n");
  IDXGIFactory4 *factory = nullptr;
  HRESULT hr = CreateDXGIFactory1(__uuidof(IDXGIFactory4), (void **)&factory);
  printf("CreateDXGIFactory1: hr=0x%08lx\n", (unsigned long)hr);
  if (FAILED(hr) || !factory) return 1;

  IDXGIAdapter1 *adapter = nullptr;
  hr = factory->EnumAdapters1(0, &adapter);
  if (SUCCEEDED(hr) && adapter) {
    DXGI_ADAPTER_DESC1 ad{};
    adapter->GetDesc1(&ad);
    printf("Adapter0: %ls (Vendor=0x%04x Device=0x%04x VRAM=%llu MB)\n",
           ad.Description, ad.VendorId, ad.DeviceId,
           (unsigned long long)(ad.DedicatedVideoMemory >> 20));
  } else {
    printf("EnumAdapters1 failed: hr=0x%08lx\n", (unsigned long)hr);
    return 2;
  }

  // 1. D3D11 smoke
  ID3D11Device *dev11 = nullptr;
  ID3D11DeviceContext *ctx11 = nullptr;
  D3D_FEATURE_LEVEL fl11 = D3D_FEATURE_LEVEL_10_0;
  D3D_FEATURE_LEVEL fls11[] = { D3D_FEATURE_LEVEL_11_1, D3D_FEATURE_LEVEL_11_0 };
  hr = D3D11CreateDevice(adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr, 0, fls11, 2,
                         D3D11_SDK_VERSION, &dev11, &fl11, &ctx11);
  printf("D3D11CreateDevice: hr=0x%08lx FL=0x%x\n", (unsigned long)hr, (unsigned)fl11);
  if (FAILED(hr)) return 3;
  ctx11->Release();
  dev11->Release();

  // 2. D3D12 smoke (Metal 4 + GPU execution + fence wait)
  ID3D12Device *dev12 = nullptr;
  hr = D3D12CreateDevice(adapter, D3D_FEATURE_LEVEL_11_0, __uuidof(ID3D12Device), (void **)&dev12);
  printf("D3D12CreateDevice: hr=0x%08lx\n", (unsigned long)hr);
  if (FAILED(hr) || !dev12) return 4;

  D3D_FEATURE_LEVEL req_fls[] = {
    D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_11_1,
    D3D_FEATURE_LEVEL_12_0, D3D_FEATURE_LEVEL_12_1, D3D_FEATURE_LEVEL_12_2
  };
  D3D12_FEATURE_DATA_FEATURE_LEVELS fl_data{ 5, req_fls, D3D_FEATURE_LEVEL_11_0 };
  dev12->CheckFeatureSupport(D3D12_FEATURE_FEATURE_LEVELS, &fl_data, sizeof(fl_data));
  D3D12_FEATURE_DATA_SHADER_MODEL sm_data{ (D3D_SHADER_MODEL)0x68 };
  dev12->CheckFeatureSupport(D3D12_FEATURE_SHADER_MODEL, &sm_data, sizeof(sm_data));
  D3D12_FEATURE_DATA_D3D12_OPTIONS5 opt5{};
  dev12->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS5, &opt5, sizeof(opt5));
  D3D12_FEATURE_DATA_D3D12_OPTIONS7 opt7{};
  dev12->CheckFeatureSupport(D3D12_FEATURE_D3D12_OPTIONS7, &opt7, sizeof(opt7));
  printf("D3D12 MaxFL=0x%x ShaderModel=0x%x RTTier=%d MeshTier=%d\n",
         (unsigned)fl_data.MaxSupportedFeatureLevel, (unsigned)sm_data.HighestShaderModel,
         (int)opt5.RaytracingTier, (int)opt7.MeshShaderTier);

  // Execute a real GPU buffer copy + fence wait
  D3D12_COMMAND_QUEUE_DESC qd{};
  qd.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
  ID3D12CommandQueue *queue = nullptr;
  ID3D12CommandAllocator *alloc = nullptr;
  ID3D12GraphicsCommandList *cl = nullptr;
  ID3D12Fence *fence = nullptr;
  hr = dev12->CreateCommandQueue(&qd, __uuidof(ID3D12CommandQueue), (void **)&queue);
  if (SUCCEEDED(hr)) hr = dev12->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, __uuidof(ID3D12CommandAllocator), (void **)&alloc);
  if (SUCCEEDED(hr)) hr = dev12->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc, nullptr, __uuidof(ID3D12GraphicsCommandList), (void **)&cl);
  if (SUCCEEDED(hr)) hr = dev12->CreateFence(0, D3D12_FENCE_FLAG_NONE, __uuidof(ID3D12Fence), (void **)&fence);
  printf("D3D12 Queue/CL/Fence: hr=0x%08lx\n", (unsigned long)hr);
  if (FAILED(hr)) return 5;

  D3D12_HEAP_PROPERTIES up_hp{ D3D12_HEAP_TYPE_UPLOAD };
  D3D12_HEAP_PROPERTIES rb_hp{ D3D12_HEAP_TYPE_READBACK };
  D3D12_RESOURCE_DESC bd{};
  bd.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
  bd.Width = 256;
  bd.Height = 1;
  bd.DepthOrArraySize = 1;
  bd.MipLevels = 1;
  bd.SampleDesc.Count = 1;
  bd.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;

  ID3D12Resource *src = nullptr, *dst = nullptr;
  hr = dev12->CreateCommittedResource(&up_hp, D3D12_HEAP_FLAG_NONE, &bd, D3D12_RESOURCE_STATE_GENERIC_READ, nullptr, __uuidof(ID3D12Resource), (void **)&src);
  if (SUCCEEDED(hr)) hr = dev12->CreateCommittedResource(&rb_hp, D3D12_HEAP_FLAG_NONE, &bd, D3D12_RESOURCE_STATE_COPY_DEST, nullptr, __uuidof(ID3D12Resource), (void **)&dst);
  if (FAILED(hr)) { printf("CreateCommittedResource failed: 0x%08lx\n", (unsigned long)hr); return 6; }

  uint32_t *mapped = nullptr;
  src->Map(0, nullptr, (void **)&mapped);
  mapped[0] = 0xCAFEBABEu;
  mapped[1] = 0x12345678u;
  src->Unmap(0, nullptr);

  cl->CopyBufferRegion(dst, 0, src, 0, 256);
  hr = cl->Close();
  ID3D12CommandList *lists[] = { cl };
  queue->ExecuteCommandLists(1, lists);
  HANDLE ev = CreateEventA(nullptr, FALSE, FALSE, nullptr);
  queue->Signal(fence, 1);
  fence->SetEventOnCompletion(1, ev);
  WaitForSingleObject(ev, 5000);
  CloseHandle(ev);

  uint32_t *readback = nullptr;
  dst->Map(0, nullptr, (void **)&readback);
  uint32_t v0 = readback[0], v1 = readback[1];
  dst->Unmap(0, nullptr);
  printf("D3D12 GPU CopyBufferRegion readback: 0x%08x 0x%08x (%s)\n",
         v0, v1, (v0 == 0xCAFEBABEu && v1 == 0x12345678u) ? "PASS" : "FAIL");
  if (v0 != 0xCAFEBABEu || v1 != 0x12345678u) return 7;

  // 3. AMD FSR 3.1 -> MetalFX stand-in check
  HMODULE ffx = LoadLibraryA("amd_fidelityfx_dx12.dll");
  printf("LoadLibrary(amd_fidelityfx_dx12.dll): %p\n", (void *)ffx);
  if (ffx) {
    auto pQuery = (PfnFfxQuery)GetProcAddress(ffx, "ffxQuery");
    auto pCreate = (PfnFfxCreateContext)GetProcAddress(ffx, "ffxCreateContext");
    auto pDestroy = (PfnFfxDestroyContext)GetProcAddress(ffx, "ffxDestroyContext");
    if (pQuery && pCreate && pDestroy) {
      ffxQueryDescGetVersions qv{};
      qv.header.type = FFX_API_QUERY_DESC_TYPE_GET_VERSIONS;
      qv.createDescType = FFX_API_CREATE_CONTEXT_DESC_TYPE_UPSCALE;
      uint64_t count = 1, vid = 0;
      const char *vname = nullptr;
      qv.outputCount = &count;
      qv.versionIds = &vid;
      qv.versionNames = &vname;
      auto rcq = pQuery(nullptr, &qv.header);
      printf("FSR3.1 ffxQuery(GET_VERSIONS): rc=%u ver=%s\n", rcq, vname ? vname : "null");

      ffxCreateBackendDX12Desc bdesc{};
      bdesc.header.type = FFX_API_CREATE_CONTEXT_DESC_TYPE_BACKEND_DX12;
      bdesc.device = dev12;
      ffxCreateContextDescUpscale udesc{};
      udesc.header.type = FFX_API_CREATE_CONTEXT_DESC_TYPE_UPSCALE;
      udesc.header.pNext = &bdesc.header;
      udesc.maxRenderSize = { 1280, 720 };
      udesc.maxUpscaleSize = { 1920, 1080 };
      ffxContext ctx = nullptr;
      auto rcc = pCreate(&ctx, &udesc.header, nullptr);
      printf("FSR3.1 ffxCreateContext(UPSCALE -> MetalFX): rc=%u ctx=%p\n", rcc, ctx);
      if (ctx) pDestroy(&ctx, nullptr);
    }
    FreeLibrary(ffx);
  }

  dst->Release(); src->Release(); fence->Release(); cl->Release(); alloc->Release(); queue->Release(); dev12->Release();
  adapter->Release(); factory->Release();
  printf("=== SMOKE PASS ===\n");
  return 0;
}
