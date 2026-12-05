import 'dart:io';

/// One local IPv4 address that can be offered for pairing or receiving.
class NetworkAddressOption {
  const NetworkAddressOption({
    required this.interfaceName,
    required this.address,
    required this.isPrivate,
    required this.isVirtual,
  });

  final String interfaceName;
  final String address;
  final bool isPrivate;
  final bool isVirtual;

  String get key => '$interfaceName\u0000$address';
}

class RawNetworkAddress {
  const RawNetworkAddress(this.interfaceName, this.address);
  final String interfaceName;
  final String address;
}

final _virtualName = RegExp(
  r'(vpn|radmin|tap|tun|virtual|vbox|vmware|hyper|docker|wsl|loopback|bluetooth|hamachi|zerotier|tailscale)',
  caseSensitive: false,
);

bool _validIpv4(String address) {
  final parts = address.split('.');
  if (parts.length != 4) return false;
  for (final part in parts) {
    final value = int.tryParse(part);
    if (value == null || value < 0 || value > 255) return false;
  }
  return true;
}

bool isPrivateIpv4(String address) {
  final parts = address.split('.').map(int.tryParse).toList();
  if (parts.length != 4 || parts.any((part) => part == null)) return false;
  final first = parts[0]!, second = parts[1]!;
  return first == 10 ||
      (first == 172 && second >= 16 && second <= 31) ||
      (first == 192 && second == 168);
}

bool isLinkLocalIpv4(String address) =>
    address.startsWith('169.254.') || address == '0.0.0.0';

/// Sorts LAN addresses without assuming the first interface is correct.
/// Private non-virtual interfaces rank first; virtual/VPN adapters remain
/// selectable but are clearly marked by the UI.
List<NetworkAddressOption> rankNetworkAddresses(
  Iterable<RawNetworkAddress> input,
) {
  final seen = <String>{};
  final options = <NetworkAddressOption>[];
  for (final raw in input) {
    if (!_validIpv4(raw.address) ||
        raw.address == '127.0.0.1' ||
        isLinkLocalIpv4(raw.address) ||
        !seen.add('${raw.interfaceName}\u0000${raw.address}')) {
      continue;
    }
    options.add(
      NetworkAddressOption(
        interfaceName: raw.interfaceName.trim().isEmpty
            ? 'Network'
            : raw.interfaceName,
        address: raw.address,
        isPrivate: isPrivateIpv4(raw.address),
        isVirtual: _virtualName.hasMatch(raw.interfaceName),
      ),
    );
  }
  int score(NetworkAddressOption option) {
    if (option.isPrivate && !option.isVirtual) return 0;
    if (option.isPrivate) return 1;
    if (!option.isVirtual) return 2;
    return 3;
  }

  options.sort((a, b) {
    final byScore = score(a).compareTo(score(b));
    if (byScore != 0) return byScore;
    final byName = a.interfaceName.toLowerCase().compareTo(
      b.interfaceName.toLowerCase(),
    );
    if (byName != 0) return byName;
    return a.address.compareTo(b.address);
  });
  return options;
}

Future<List<NetworkAddressOption>> discoverNetworkAddresses() async {
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
    includeLoopback: false,
    includeLinkLocal: false,
  );
  return rankNetworkAddresses([
    for (final interface in interfaces)
      for (final address in interface.addresses)
        if (address.type == InternetAddressType.IPv4)
          RawNetworkAddress(interface.name, address.address),
  ]);
}
