// winsock2.h has to come before windows.h, hence the separate file.
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <netlistmgr.h>
#include <windows.h>

#include "network_info.h"

#include <map>

namespace {

std::wstring GuidText(const GUID& id) {
  wchar_t text[64] = {};
  ::StringFromGUID2(id, text, 64);
  return text;
}

// Adapter id -> network category (NLM_NETWORK_CATEGORY).
std::map<std::wstring, int> Categories() {
  std::map<std::wstring, int> out;
  INetworkListManager* manager = nullptr;
  if (FAILED(::CoCreateInstance(__uuidof(NetworkListManager), nullptr, CLSCTX_ALL,
                                IID_PPV_ARGS(&manager)))) {
    return out;
  }
  IEnumNetworkConnections* connections = nullptr;
  if (SUCCEEDED(manager->GetNetworkConnections(&connections)) && connections) {
    INetworkConnection* connection = nullptr;
    ULONG fetched = 0;
    while (connections->Next(1, &connection, &fetched) == S_OK && fetched == 1) {
      GUID adapter = {};
      INetwork* network = nullptr;
      if (SUCCEEDED(connection->GetAdapterId(&adapter)) &&
          SUCCEEDED(connection->GetNetwork(&network)) && network) {
        NLM_NETWORK_CATEGORY category;
        if (SUCCEEDED(network->GetCategory(&category))) {
          out[GuidText(adapter)] = static_cast<int>(category);
        }
        network->Release();
      }
      connection->Release();
    }
    connections->Release();
  }
  manager->Release();
  return out;
}

}  // namespace

std::vector<PcAddress> GetPcAddresses() {
  std::vector<PcAddress> out;
  const ULONG flags = GAA_FLAG_INCLUDE_GATEWAYS | GAA_FLAG_SKIP_ANYCAST |
                      GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
  ULONG size = 32 * 1024;
  std::vector<BYTE> buffer;
  ULONG error = ERROR_BUFFER_OVERFLOW;
  for (int i = 0; i < 3 && error == ERROR_BUFFER_OVERFLOW; i++) {
    buffer.resize(size);
    error = ::GetAdaptersAddresses(AF_INET, flags, nullptr,
                                   reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()), &size);
  }
  if (error != NO_ERROR) return out;

  const auto categories = Categories();
  for (auto* a = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data()); a; a = a->Next) {
    if (a->OperStatus != IfOperStatusUp || a->IfType == IF_TYPE_SOFTWARE_LOOPBACK) continue;
    const std::string id = a->AdapterName;  // "{GUID}", plain ASCII.
    const auto found = categories.find(std::wstring(id.begin(), id.end()));
    for (auto* u = a->FirstUnicastAddress; u; u = u->Next) {
      char text[INET_ADDRSTRLEN] = {};
      const auto* in = reinterpret_cast<const sockaddr_in*>(u->Address.lpSockaddr);
      if (!::inet_ntop(AF_INET, &in->sin_addr, text, sizeof(text))) continue;
      out.push_back({text, a->FirstGatewayAddress != nullptr,
                     found == categories.end() ? -1 : found->second});
    }
  }
  return out;
}
