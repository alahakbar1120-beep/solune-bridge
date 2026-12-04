import 'package:material_ui/material_ui.dart';

import 'bridge.dart';
import 'model.dart';
import 'paper.dart';

class ConnectPage extends StatefulWidget {
  const ConnectPage(this.bridge, {super.key});
  final Bridge bridge;
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _hide = true;
  String? _error;

  Future<void> _connect({bool create = false}) async {
    if (_busy || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.bridge.connect(
        Account(_email.text.trim(), _password.text),
        create: create,
      );
      if (mounted) _password.clear();
    } on BridgeError catch (error) {
      if (!mounted) return;
      if (!create && error.status == 404) {
        final shouldCreate = await paperDialog<bool>(
          context,
          (context) => AlertDialog(
            title: const Text('Создать папку Solune Bridge?'),
            content: const Text(
              'Koofr не нашёл папку Solune Bridge. Она нужна для файлов и текстов.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Отмена'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Создать'),
              ),
            ],
          ),
        );
        if (!mounted) return;
        if (shouldCreate == true) {
          setState(() => _busy = false);
          await _connect(create: true);
        } else {
          setState(() => _error = 'Папка Solune Bridge не найдена.');
        }
      } else {
        setState(() => _error = error.message);
      }
    } catch (error) {
      if (mounted) setState(() => _error = errorLabel(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 860;
            final brand = _ConnectBrand(wide: wide);
            final form = Form(
              key: _form,
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Подключение к Koofr',
                      style: theme.textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 9),
                    Text(
                      'Введите почту и пароль приложения, созданный в Koofr.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 24),
                    TextFormField(
                      controller: _email,
                      enabled: !_busy,
                      keyboardType: TextInputType.emailAddress,
                      autofillHints: const [AutofillHints.username],
                      textInputAction: TextInputAction.next,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: 'Электронная почта',
                        prefixIcon: Icon(Icons.alternate_email_rounded),
                      ),
                      validator: (value) =>
                          RegExp(r'^[^\s:@]+@[^\s:@]+$')
                              .hasMatch(value?.trim() ?? '')
                          ? null
                          : 'Проверьте адрес электронной почты.',
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _password,
                      enabled: !_busy,
                      obscureText: _hide,
                      autocorrect: false,
                      enableSuggestions: false,
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _connect(),
                      decoration: InputDecoration(
                        labelText: 'Пароль приложения',
                        prefixIcon: const Icon(Icons.lock_outline_rounded),
                        suffixIcon: IconButton(
                          tooltip: _hide ? 'Показать пароль' : 'Скрыть пароль',
                          onPressed: () => setState(() => _hide = !_hide),
                          icon: Icon(
                            _hide
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                      ),
                      validator: (value) => (value ?? '').isEmpty
                          ? 'Введите пароль приложения.'
                          : null,
                    ),
                    AnimatedSize(
                      duration: PaperMotion.of(context),
                      child: _error == null
                          ? const SizedBox(height: 18)
                          : Padding(
                              padding: const EdgeInsets.symmetric(vertical: 13),
                              child: Semantics(
                                liveRegion: true,
                                child: Text(
                                  _error!,
                                  style: TextStyle(
                                    color: theme.colorScheme.error,
                                  ),
                                ),
                              ),
                            ),
                    ),
                    FilledButton.icon(
                      onPressed: _busy ? null : _connect,
                      icon: _busy
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.arrow_forward_rounded),
                      label: Text(_busy ? 'Подключение…' : 'Подключиться'),
                    ),
                  ],
                ),
              ),
            );
            return SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.symmetric(
                horizontal: wide ? 48 : 22,
                vertical: wide ? 36 : 20,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: (constraints.maxHeight - (wide ? 72 : 40)).clamp(
                    0,
                    double.infinity,
                  ),
                ),
                child: Align(
                  alignment: wide ? Alignment.center : const Alignment(0, -.45),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: wide ? 960 : 480),
                    child: wide
                        ? PaperPanel(
                            radius: 28,
                            child: IntrinsicHeight(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Expanded(child: brand),
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.all(42),
                                      child: form,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              brand,
                              const SizedBox(height: 22),
                              PaperPanel(
                                padding: const EdgeInsets.all(20),
                                child: form,
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _ConnectBrand extends StatelessWidget {
  const _ConnectBrand({required this.wide});
  final bool wide;
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final identity = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        BrandMark(size: wide ? 51 : 44),
        const SizedBox(width: 12),
        Flexible(
          child: Text('Solune Bridge', style: theme.textTheme.titleLarge),
        ),
      ],
    );
    if (!wide) return identity;
    return Container(
      color: PaperColors.of(context).rail,
      padding: const EdgeInsets.all(42),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          identity,
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 25),
            child: Row(
              children: [
                _DeviceTile(Icons.desktop_windows_outlined),
                Expanded(child: Divider(indent: 12, endIndent: 12)),
                Icon(
                  Icons.cloud_outlined,
                  color: theme.colorScheme.primary,
                  size: 34,
                ),
                Expanded(child: Divider(indent: 12, endIndent: 12)),
                _DeviceTile(Icons.smartphone_rounded),
              ],
            ),
          ),
          Text(
            'Файлы и тексты\nна Windows и Android',
            style: theme.textTheme.headlineMedium,
          ),
        ],
      ),
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile(this.icon);
  final IconData icon;
  @override
  Widget build(BuildContext context) => PaperPanel(
    radius: 17,
    padding: const EdgeInsets.all(13),
    child: Icon(icon, color: Theme.of(context).colorScheme.primary, size: 29),
  );
}
