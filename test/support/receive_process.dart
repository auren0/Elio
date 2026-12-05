import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:elio/core/transfers/network_transfer.dart';

Future<void> main(List<String> arguments) async {
  final ca = await File('test/fixtures/tls/ca.pem').readAsBytes();
  final certificate = await File('test/fixtures/tls/server.pem').readAsBytes();
  final key = await File('test/fixtures/tls/server.key').readAsBytes();
  final peerPem = await File('test/fixtures/tls/client.pem').readAsString();
  final peerDer = base64.decode(
    peerPem.replaceAll(RegExp(r'-----[^-]+-----|\s'), ''),
  );
  final identity = TransferIdentity(
    certificate: certificate,
    privateKey: key,
    trustedCa: ca,
    peerSha256: sha256.convert(peerDer).toString(),
  );
  final server = await NetworkTransfer.bind(
    address: InternetAddress.loopbackIPv4,
    port: 0,
    identity: identity,
  );
  try {
    stdout.writeln(server.port);
    await stdout.flush();
    final socket = await server.first.timeout(const Duration(seconds: 20));
    await NetworkTransfer.receive(
      socket: socket,
      identity: identity,
      destination: Directory(arguments.single),
      maxBytes: 1024 * 1024,
      onOffer: (_) async => true,
    );
  } finally {
    await server.close();
  }
}
