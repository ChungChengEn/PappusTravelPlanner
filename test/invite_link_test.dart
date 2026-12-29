import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelplanner/features/collaboration/invite_link.dart';

void main() {
  final token = '${'a' * 41}-_';
  const host = 'trips.example.org:8443';
  final link = 'pappus-invite://$host/#pappus-invite=$token';
  final https = 'https://$host/#pappus-invite=$token';

  test('a mobile invite maps to its canonical HTTPS link', () {
    expect(inviteFromDeepLink(link), https);
    expect(
      inviteFromDeepLink(link.replaceFirst(host, 'trips.example.org')),
      https.replaceFirst(host, 'trips.example.org'),
    );
  });

  test('ignore access links, ambiguous origins and invalid tokens', () {
    for (final invalid in [
      https,
      'pappus://trip?id=1',
      link.replaceFirst('#pappus-invite=', '#pappus-access='),
      link.replaceFirst('#pappus-invite=', '?pappus-invite='),
      link.replaceFirst(host, 'user@$host'),
      link.replaceFirst(host, 'trips.example.org:65536'),
      link.replaceFirst(host, '$host/path'),
      link.replaceFirst(host, '$host?next='),
      link.replaceFirst('/#', '#'),
      link.replaceFirst(host, 'a' * 512),
      link.substring(0, link.length - 1),
      '${link}a',
      '$link#pappus-access=$token',
      '$link\n',
    ]) {
      expect(inviteFromDeepLink(invalid), isNull);
    }
  });

  testWidgets(
    'deliver the cold launch once and subsequent taps while running',
    (tester) async {
      final received = <String>[];
      void send(String raw) {
        tester.binding.channelBuffers.push(
          'dev.calyptra.pappus/invite',
          const StringCodec().encodeMessage(raw),
          (_) {},
        );
      }

      send(link);
      setInviteLinkHandler(received.add);
      await tester.pump();
      expect(received, [https]);
      send(link.replaceFirst('#pappus-invite=', '#pappus-access='));
      send(link.replaceFirst(host, 'other.example.org'));
      await tester.pump();
      setInviteLinkHandler(null);
      expect(received, [https, https.replaceFirst(host, 'other.example.org')]);
    },
    skip: kIsWeb,
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );
}
