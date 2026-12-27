// Which of this PC's addresses a phone can use, and whether Windows treats
// that network as Public (where its firewall normally blocks phones).

import 'dart:io';

import '../shell.dart';

class PcAddress {
  const PcAddress(this.address, {required this.hasGateway, this.isPublic = false});
  final String address;

  /// False for networks that only exist inside the PC (Hyper-V, WSL).
  final bool hasGateway;
  final bool isPublic;
}

/// The addresses to offer phones: those on a network with a router. If there
/// is none (e.g. a hotspot run by this PC), every usable address.
List<PcAddress> phoneAddresses(List<PcAddress> all) {
  final usable = [
    for (final a in all)
      if (!a.address.startsWith('127.') && !a.address.startsWith('169.254.')) a,
  ];
  final routed = [for (final a in usable) if (a.hasGateway) a];
  return routed.isEmpty ? usable : routed;
}

Future<List<PcAddress>> readPhoneAddresses() async {
  try {
    return phoneAddresses(await Shell.pcAddresses());
  } catch (_) {
    // Windows wouldn't say: list the addresses without the details.
    try {
      final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
      return phoneAddresses([
        for (final i in list)
          for (final a in i.addresses) PcAddress(a.address, hasGateway: false),
      ]);
    } catch (_) {
      return const [];
    }
  }
}
