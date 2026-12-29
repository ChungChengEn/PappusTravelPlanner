import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'collaboration_api.dart';

/// The HTTPS landing page changes only the scheme, and only for an invite.
/// Recheck the whole URL here since any app can send a custom-scheme link.
String? inviteFromDeepLink(String raw) {
  const prefix = 'pappus-invite://';
  if (raw.length > 512 || !raw.startsWith(prefix)) return null;
  final link = raw.replaceFirst(prefix, 'https://');
  try {
    final invite = CollaborationApi.parseInvite(link);
    final canonical = '${invite.server.origin}/#pappus-invite=${invite.token}';
    return link == canonical ? link : null;
  } on FormatException {
    return null;
  }
}

const _channel = BasicMessageChannel<String>(
  'dev.calyptra.pappus/invite',
  StringCodec(),
);

/// Native code sends the launch URL once, then new taps. Flutter buffers one
/// message until this handler is registered. Receiving it never joins a plan.
void setInviteLinkHandler(ValueChanged<String>? onInvite) {
  if (kIsWeb ||
      (defaultTargetPlatform != TargetPlatform.android &&
          defaultTargetPlatform != TargetPlatform.iOS)) {
    return;
  }
  if (onInvite == null) {
    _channel.setMessageHandler(null);
    return;
  }
  _channel.setMessageHandler((raw) async {
    final invite = raw == null ? null : inviteFromDeepLink(raw);
    if (invite != null) onInvite(invite);
    return null;
  });
}
