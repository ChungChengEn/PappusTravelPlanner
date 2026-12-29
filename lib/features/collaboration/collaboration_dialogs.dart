part of 'collaboration_screen.dart';

Future<bool> _confirm(BuildContext context, String title, String action) async {
  final l = AppLocalizations.of(context);
  return await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(title),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(l.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;
}

/// Access credentials are never rendered as QR codes or put on a share sheet.
Future<void> _showLink(BuildContext context, String link, {String? role}) {
  final l = AppLocalizations.of(context);
  final invite = role != null;
  final qr = invite && link.length < 1000
      ? QrImage(
          QrCode.fromData(data: link, errorCorrectLevel: QrErrorCorrectLevel.M),
        )
      : null;
  return showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      scrollable: true,
      title: Text(role != null ? l.roleLabel(role) : l.accessTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (qr != null) ...[
            FittedBox(
              fit: BoxFit.scaleDown,
              child: CustomPaint(
                size: const Size.square(240),
                painter: _QrPainter(qr),
              ),
            ),
            const SizedBox(height: 16),
          ],
          Text(invite ? l.linkHint : l.accessHint),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: Text(MaterialLocalizations.of(c).closeButtonLabel),
        ),
        FilledButton.icon(
          icon: const Icon(Icons.copy_outlined),
          label: Text(l.copyAccess),
          onPressed: () async {
            try {
              await Clipboard.setData(ClipboardData(text: link));
              if (c.mounted) Navigator.pop(c);
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text(l.copyOk)));
              }
            } catch (_) {
              if (c.mounted) {
                await showDialog<void>(
                  context: c,
                  builder: (_) => AlertDialog(content: SelectableText(link)),
                );
              }
            }
          },
        ),
      ],
    ),
  );
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image);
  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..isAntiAlias = false
      ..color = Colors.white;
    canvas.drawRect(Offset.zero & size, paint);
    paint.color = Colors.black;
    final count = image.moduleCount;
    final unit = size.shortestSide / (count + 8);
    for (var y = 0; y < count; y++) {
      for (var x = 0; x < count; x++) {
        if (image.isDark(y, x)) {
          canvas.drawRect(
            Rect.fromLTWH((x + 4) * unit, (y + 4) * unit, unit, unit),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) => image != oldDelegate.image;
}

Future<PlanEntry?> _editStop(
  BuildContext context,
  PlanEntry? old, {
  PlanEntry? compare,
  bool asNew = false,
}) {
  final l = AppLocalizations.of(context);
  final form = GlobalKey<FormState>();
  var title = old?.title ?? '';
  var day = old?.day ?? 1;
  var time = old?.time ?? '';
  var location = old?.location ?? '';
  return showDialog<PlanEntry>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(old == null || asNew ? l.addPlace : l.editPlace),
      scrollable: true,
      content: Form(
        key: form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (compare != null)
              Text(
                '${l.currentStop} · ${compare.title} · ${_details(l, compare)}',
              ),
            if (asNew) Text(l.newStopWarning),
            TextFormField(
              initialValue: title,
              decoration: InputDecoration(labelText: l.fieldTitle),
              maxLength: 240,
              validator: (t) =>
                  (t ?? '').trim().isEmpty ? l.titleValidator : null,
              onSaved: (t) => title = t!.trim(),
            ),
            TextFormField(
              initialValue: '$day',
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: l.fieldDay),
              validator: (t) {
                final n = int.tryParse(t ?? '') ?? 0;
                return n < 1 || n > 3650 ? '1–3650' : null;
              },
              onSaved: (t) => day = int.parse(t!),
            ),
            TextFormField(
              initialValue: time,
              keyboardType: TextInputType.datetime,
              decoration: InputDecoration(
                labelText: l.timeStart,
                hintText: 'HH:mm',
              ),
              validator: (t) =>
                  (t ?? '').isEmpty ||
                      RegExp(r'^([01]\d|2[0-3]):[0-5]\d$').hasMatch(t!)
                  ? null
                  : 'HH:mm',
              onSaved: (t) => time = t!,
            ),
            TextFormField(
              initialValue: location,
              maxLength: 500,
              decoration: InputDecoration(labelText: l.fieldPlace),
              onSaved: (t) => location = t!.trim(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(l.cancel)),
        FilledButton(
          onPressed: () {
            if (!form.currentState!.validate()) return;
            form.currentState!.save();
            Navigator.pop(
              c,
              PlanEntry(
                id: asNew ? '' : old?.id ?? '',
                day: day,
                title: title,
                time: time,
                location: location,
              ),
            );
          },
          child: Text(l.save),
        ),
      ],
    ),
  );
}
