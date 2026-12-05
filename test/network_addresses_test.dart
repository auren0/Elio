import 'package:elio/core/transfers/network_addresses.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('ranks home LAN addresses before VPN and virtual adapters', () {
    final ranked = rankNetworkAddresses(const [
      RawNetworkAddress('Ethernet', '192.168.0.131'),
      RawNetworkAddress('Radmin VPN', '26.48.113.192'),
      RawNetworkAddress('VirtualBox Host-Only', '192.168.56.1'),
      RawNetworkAddress('Loopback', '127.0.0.1'),
      RawNetworkAddress('Link local', '169.254.10.20'),
      RawNetworkAddress('Wi-Fi', '10.0.0.42'),
      RawNetworkAddress('Public', '203.0.113.9'),
    ]);
    expect(ranked.map((entry) => entry.address), [
      '192.168.0.131',
      '10.0.0.42',
      '192.168.56.1',
      '203.0.113.9',
      '26.48.113.192',
    ]);
    expect(ranked[0].isPrivate, isTrue);
    expect(ranked[0].isVirtual, isFalse);
    expect(ranked[2].isVirtual, isTrue);
    expect(ranked[4].isVirtual, isTrue);
  });

  test('excludes invalid, loopback, link-local and duplicate addresses', () {
    final ranked = rankNetworkAddresses(const [
      RawNetworkAddress('Ethernet', '192.168.1.5'),
      RawNetworkAddress('Ethernet', '192.168.1.5'),
      RawNetworkAddress('Loopback', '127.0.0.1'),
      RawNetworkAddress('Bad', '999.1.1.1'),
      RawNetworkAddress('Link local', '169.254.2.3'),
      RawNetworkAddress('Any', '0.0.0.0'),
    ]);
    expect(ranked, hasLength(1));
    expect(ranked.single.address, '192.168.1.5');
  });

  test('classifies private IPv4 ranges and empty results', () {
    expect(isPrivateIpv4('10.1.2.3'), isTrue);
    expect(isPrivateIpv4('172.16.0.1'), isTrue);
    expect(isPrivateIpv4('172.31.255.254'), isTrue);
    expect(isPrivateIpv4('172.32.0.1'), isFalse);
    expect(isPrivateIpv4('192.168.0.131'), isTrue);
    expect(isPrivateIpv4('8.8.8.8'), isFalse);
    expect(rankNetworkAddresses(const []), isEmpty);
  });
}
