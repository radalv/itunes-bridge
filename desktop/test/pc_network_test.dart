import 'package:flutter_test/flutter_test.dart';
import 'package:music_sync/sync/pc_network.dart';

void main() {
  test('virtual networks inside the PC are not offered to phones', () {
    final list = phoneAddresses(const [
      PcAddress('172.24.80.1', hasGateway: false, isPublic: true),
      PcAddress('169.254.7.163', hasGateway: false),
      PcAddress('10.0.0.19', hasGateway: true),
    ]);
    expect(list.map((a) => a.address), ['10.0.0.19']);
    expect(list.any((a) => a.isPublic), isFalse, reason: 'only the real network decides the warning');
  });

  test('without a router every usable address is offered', () {
    final list = phoneAddresses(const [
      PcAddress('127.0.0.1', hasGateway: false),
      PcAddress('192.168.137.1', hasGateway: false),
    ]);
    expect(list.map((a) => a.address), ['192.168.137.1']);
  });
}
