import 'dart:io';

import 'package:crypto/crypto.dart';

/// Hashes a file incrementally without retaining its contents in memory.
Future<String> sha256File(File file, {void Function()? checkCancelled}) async =>
    (await sha256
            .bind(
              file.openRead().map((chunk) {
                checkCancelled?.call();
                return chunk;
              }),
            )
            .first)
        .toString();
