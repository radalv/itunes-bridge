#ifndef RUNNER_NETWORK_INFO_H_
#define RUNNER_NETWORK_INFO_H_

#include <string>
#include <vector>

// An IPv4 address of this PC and the network it is on.
struct PcAddress {
  std::string address;
  bool has_gateway;  // False for networks that only exist inside the PC.
  int category;      // 0 public, 1 private, 2 domain, -1 unknown.
};

std::vector<PcAddress> GetPcAddresses();

#endif  // RUNNER_NETWORK_INFO_H_
