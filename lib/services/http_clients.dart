// ═══════════════════════════════════════════════════════════════════════════
// The app's shared HTTP clients (A4). One per job, instead of a new client
// built by hand in each file:
//
//   ApiService.instance.dio  — the MITRA API: sign-in token, home-state rule,
//                              token renewal on 401. Most calls use this.
//   HttpClients.plainApi()   — the MITRA API WITHOUT that sign-in logic: only
//                              to get or renew the sign-in tokens themselves
//                              (the main client would loop on its own 401s).
//   HttpClients.download     — files from storage and other sites (content
//                              packs, pictures, narration, the address lookup).
//                              Never carries the MITRA sign-in token.
//
// Both have timeouts, so a stalled network can't hang a screen. Streaming
// downloads to files with progress (topic/model/video caches) keep using
// dart:io HttpClient on purpose.
// ═══════════════════════════════════════════════════════════════════════════
import 'package:dio/dio.dart';

import 'api_service.dart';

abstract class HttpClients {
  /// MITRA API without the sign-in interceptor (token exchange / renewal).
  static Dio plainApi() => Dio(BaseOptions(
        baseUrl: ApiService.instance.dio.options.baseUrl,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
        headers: {
          'Content-Type': 'application/json',
          'Origin': ApiService.origin,
        },
      ));

  /// Files and outside sites. No MITRA token, ever.
  static final Dio download = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 30),
  ));
}
