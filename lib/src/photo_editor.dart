import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'bridge.dart';
import 'model.dart';

typedef PreparedPhoto = ({File file, String name, bool temporary});

const _wholePhoto = Rect.fromLTWH(0, 0, 1, 1);

class PhotoEditorPage extends StatefulWidget {
  const PhotoEditorPage(
    this.source,
    this.name, {
    this.onSend,
    this.closeAfterSend = true,
    super.key,
  });

  final File source;
  final String name;
  final Future<void> Function(PreparedPhoto)? onSend;
  final bool closeAfterSend;

  @override
  State<PhotoEditorPage> createState() => _PhotoEditorPageState();
}

class _PhotoEditorPageState extends State<PhotoEditorPage> {
  late final _name = TextEditingController(
    text: p.basenameWithoutExtension(widget.name),
  );
  ui.Image? _preview;
  bool _loading = true;
  bool _cropping = false;
  bool _sending = false;
  Rect _crop = _wholePhoto;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadPreview();
  }

  Future<void> _loadPreview() async {
    try {
      final image = await _decodePhoto(widget.source, preview: true);
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(() => _preview = image);
    } catch (_) {
      // The original can still be sent if this device cannot render it.
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _send() async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    File? output;
    try {
      final cropped = _crop != _wholePhoto;
      final originalSuffix = p.extension(widget.name);
      final suffix = cropped ? '.png' : originalSuffix;
      final typedName = _name.text.trim();
      final ending = [suffix, originalSuffix].firstWhere(
        (value) => typedName.toLowerCase().endsWith(value.toLowerCase()),
        orElse: () => '',
      );
      final stem = typedName.substring(0, typedName.length - ending.length);
      final name = validateName('${validateName(stem)}$suffix');
      if (cropped) output = await _cropPhoto(widget.source, _crop);
      if (!mounted) {
        await output?.delete();
        await output?.parent.delete();
        return;
      }
      final photo = (
        file: output ?? widget.source,
        name: name,
        temporary: output != null,
      );
      await widget.onSend?.call(photo);
      if (!mounted) return;
      if (widget.closeAfterSend) {
        Navigator.pop<PreparedPhoto>(context, photo);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Фото добавлено в очередь')),
        );
      }
    } catch (error) {
      if (output != null) {
        try {
          await output.delete();
          await output.parent.delete();
        } on FileSystemException {
          // The system can reclaim this cache.
        }
      }
      if (mounted) setState(() => _error = errorLabel(error));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _preview?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final image = _preview;
    final cropped = _crop != _wholePhoto;
    return PopScope(
      canPop: !_sending,
      child: Scaffold(
        appBar: AppBar(title: const Text('Отправить фото')),
        body: SafeArea(
          child: LayoutBuilder(
            builder: (context, constraints) => Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: SingleChildScrollView(
                  physics: _cropping
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 22),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: (constraints.maxHeight * .63).clamp(100, 500),
                        child: ColoredBox(
                          color: theme.colorScheme.surfaceContainerHighest,
                          child: Center(
                            child: image != null
                                ? _CropPreview(
                                    image: image,
                                    crop: _crop,
                                    editing: _cropping && !_sending,
                                    onChanged: (crop) =>
                                        setState(() => _crop = crop),
                                  )
                                : _loading
                                ? const CircularProgressIndicator()
                                : const Padding(
                                    padding: EdgeInsets.all(16),
                                    child: Text(
                                      'Для этого фото недоступны предпросмотр и кадрирование.',
                                      textAlign: TextAlign.center,
                                    ),
                                  ),
                          ),
                        ),
                      ),
                      if (image != null)
                        Wrap(
                          spacing: 6,
                          children: [
                            TextButton.icon(
                              icon: Icon(
                                _cropping ? Icons.check : Icons.crop_rounded,
                              ),
                              label: Text(_cropping ? 'Готово' : 'Обрезать'),
                              onPressed: _sending
                                  ? null
                                  : () {
                                      FocusManager.instance.primaryFocus
                                          ?.unfocus();
                                      setState(() => _cropping = !_cropping);
                                    },
                            ),
                            if (cropped)
                              TextButton(
                                onPressed: _sending
                                    ? null
                                    : () => setState(() => _crop = _wholePhoto),
                                child: const Text('Сбросить кадрирование'),
                              ),
                          ],
                        ),
                      if (_cropping)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            'Потяните за угол рамки, чтобы обрезать фото.',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _name,
                        enabled: !_sending,
                        decoration: InputDecoration(
                          labelText: 'Имя файла',
                          suffixText: cropped
                              ? '.png'
                              : p.extension(widget.name),
                        ),
                      ),
                      if (_error case final error?)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            error,
                            style: TextStyle(color: theme.colorScheme.error),
                          ),
                        ),
                      const SizedBox(height: 14),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: FilledButton.icon(
                          onPressed: _sending ? null : _send,
                          icon: const Icon(Icons.cloud_upload_outlined),
                          label: Text(_sending ? 'Подготовка…' : 'Отправить'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<ui.Image> _decodePhoto(File file, {bool preview = false}) async {
  final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final scale =
          preview && math.max(descriptor.width, descriptor.height) > 1400;
      final codec = await descriptor.instantiateCodec(
        targetWidth: scale && descriptor.width >= descriptor.height
            ? 1400
            : null,
        targetHeight: scale && descriptor.height > descriptor.width
            ? 1400
            : null,
      );
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Future<File> _cropPhoto(File file, Rect crop) async {
  final image = await _decodePhoto(file);
  try {
    final left = (crop.left * image.width).floor();
    final top = (crop.top * image.height).floor();
    final width = (crop.right * image.width).ceil() - left;
    final height = (crop.bottom * image.height).ceil() - top;
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      image,
      Rect.fromLTWH(
        left.toDouble(),
        top.toDouble(),
        width.toDouble(),
        height.toDouble(),
      ),
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint(),
    );
    final picture = recorder.endRecording();
    try {
      final output = await picture.toImage(width, height);
      try {
        final data = await output.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw const BridgeError('Не удалось обрезать фото.');
        final temp = await getTemporaryDirectory();
        final directory = await temp.createTemp('solune-photo-');
        final target = File(p.join(directory.path, 'photo.png'));
        try {
          return await target.writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          );
        } catch (_) {
          if (await target.exists()) await target.delete();
          await directory.delete();
          rethrow;
        }
      } finally {
        output.dispose();
      }
    } finally {
      picture.dispose();
    }
  } finally {
    image.dispose();
  }
}

class _CropPreview extends StatefulWidget {
  const _CropPreview({
    required this.image,
    required this.crop,
    required this.editing,
    required this.onChanged,
  });
  final ui.Image image;
  final Rect crop;
  final bool editing;
  final ValueChanged<Rect> onChanged;

  @override
  State<_CropPreview> createState() => _CropPreviewState();
}

class _CropPreviewState extends State<_CropPreview> {
  int? _corner;
  bool _moving = false;
  Offset _dragStart = Offset.zero;
  Rect _initialCrop = _wholePhoto;

  Rect _pixels(Rect crop, Size size) => Rect.fromLTRB(
    crop.left * size.width,
    crop.top * size.height,
    crop.right * size.width,
    crop.bottom * size.height,
  );

  void _start(Offset position, Rect crop) {
    _corner = null;
    _moving = false;
    _dragStart = position;
    _initialCrop = widget.crop;
    final corners = [
      crop.topLeft,
      crop.topRight,
      crop.bottomLeft,
      crop.bottomRight,
    ];
    for (var index = 0; index < corners.length; index++) {
      if ((position - corners[index]).distance <= 30) {
        _corner = index;
        return;
      }
    }
    _moving = crop.contains(position);
  }

  void _drag(Offset position, Size size) {
    final delta = position - _dragStart;
    final dx = delta.dx / size.width;
    final dy = delta.dy / size.height;
    final crop = _initialCrop;
    final corner = _corner;
    if (corner != null) {
      const minimum = .10;
      final left = corner.isEven;
      final top = corner < 2;
      widget.onChanged(
        Rect.fromLTRB(
          left ? (crop.left + dx).clamp(0, crop.right - minimum) : crop.left,
          top ? (crop.top + dy).clamp(0, crop.bottom - minimum) : crop.top,
          left ? crop.right : (crop.right + dx).clamp(crop.left + minimum, 1),
          top ? crop.bottom : (crop.bottom + dy).clamp(crop.top + minimum, 1),
        ),
      );
    } else if (_moving) {
      widget.onChanged(
        crop.shift(
          Offset(
            dx.clamp(-crop.left, 1 - crop.right),
            dy.clamp(-crop.top, 1 - crop.bottom),
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final source = Size(
        widget.image.width.toDouble(),
        widget.image.height.toDouble(),
      );
      final size = applyBoxFit(
        BoxFit.contain,
        source,
        constraints.biggest,
      ).destination;
      final crop = _pixels(widget.crop, size);
      return Center(
        child: SizedBox.fromSize(
          size: size,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanDown: widget.editing
                ? (details) => _start(details.localPosition, crop)
                : null,
            onPanUpdate: widget.editing
                ? (details) => _drag(details.localPosition, size)
                : null,
            child: CustomPaint(
              foregroundPainter: _CropOverlay(crop, widget.editing),
              child: RawImage(image: widget.image, fit: BoxFit.fill),
            ),
          ),
        ),
      );
    },
  );
}

class _CropOverlay extends CustomPainter {
  const _CropOverlay(this.crop, this.editing);
  final Rect crop;
  final bool editing;

  @override
  void paint(Canvas canvas, Size size) {
    if (!editing && crop == (Offset.zero & size)) return;
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(crop),
      Paint()..color = Colors.black54,
    );
    final border = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    canvas.drawRect(crop.deflate(1), border);
    if (editing) {
      border.style = PaintingStyle.fill;
      for (final corner in [
        crop.topLeft,
        crop.topRight,
        crop.bottomLeft,
        crop.bottomRight,
      ]) {
        canvas.drawCircle(
          Offset(
            corner.dx.clamp(5, math.max(5, size.width - 5)),
            corner.dy.clamp(5, math.max(5, size.height - 5)),
          ),
          5,
          border,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_CropOverlay oldDelegate) =>
      crop != oldDelegate.crop || editing != oldDelegate.editing;
}
