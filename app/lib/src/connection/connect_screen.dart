import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/gto_api.dart';
import '../common/info_button.dart';
import 'built_in_server.dart';
import 'local_server.dart';
import 'saved_server.dart';
import 'server_connection.dart';

enum ConnectionMode { local, remote }

/// First screen: choose between solving on this computer and connecting to a
/// server.
class ConnectScreen extends ConsumerStatefulWidget {
  const ConnectScreen({super.key, this.localSupported});

  /// Whether to offer solving on this computer. Defaults to what the
  /// platform allows; tests set it.
  final bool? localSupported;

  @override
  ConsumerState<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends ConsumerState<ConnectScreen> {
  final _formKey = GlobalKey<FormState>();
  // The server connected to last fills in the form, else a server compiled
  // into this build.
  late final TextEditingController _hostController;
  late final TextEditingController _portController;
  late final TextEditingController _passwordController;
  late bool _rememberPassword;

  late final bool _localSupported =
      widget.localSupported ?? localSolvingSupported;
  late ConnectionMode _mode;
  bool _connecting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final builtIn = ref.read(builtInServerProvider);
    final saved = ref.read(savedServerProvider);
    final host = saved?.host ?? builtIn?.host ?? '127.0.0.1';
    _hostController = TextEditingController(text: host);
    _portController = TextEditingController(
      text: '${saved?.port ?? builtIn?.port ?? 50051}',
    );
    _passwordController = TextEditingController(
      text:
          saved?.password ??
          // The built-in password belongs to the built-in server only.
          (builtIn != null && host == builtIn.host ? builtIn.password : ''),
    );
    _rememberPassword = saved?.password != null;
    _mode = _localSupported && builtIn == null
        ? ConnectionMode.local
        : ConnectionMode.remote;
  }

  @override
  void dispose() {
    _hostController.dispose();
    _portController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    if (_mode == ConnectionMode.remote && !_formKey.currentState!.validate()) {
      return;
    }
    setState(() {
      _connecting = true;
      _error = null;
    });
    try {
      final GtoApi api;
      if (_mode == ConnectionMode.local) {
        api = await ref.read(localConnectorProvider)();
      } else {
        final target = RemoteTarget(
          host: _hostController.text.trim(),
          port: int.parse(_portController.text.trim()),
          password: _passwordController.text.trim(),
        );
        api = await ref.read(remoteConnectorProvider)(target);
        ref
            .read(savedServerProvider.notifier)
            .save(
              SavedServer(
                host: target.host,
                port: target.port,
                password: _rememberPassword ? target.password : null,
              ),
            );
      }
      // The app switches to the home screen when this is set.
      ref.read(connectionProvider.notifier).connected(api);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is LocalServerException
            ? error.message
            : describeError(error);
        _connecting = false;
      });
    }
  }

  void _setRememberPassword(bool remember) {
    setState(() => _rememberPassword = remember);
    // Forget a saved password at once, not only after the next connect.
    final saved = ref.read(savedServerProvider);
    if (!remember && saved != null && saved.password != null) {
      ref
          .read(savedServerProvider.notifier)
          .save(SavedServer(host: saved.host, port: saved.port));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Shown until the next attempt: why we are back on this screen.
    final lost = ref.watch(connectionLostProvider);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('K15 GTO', style: theme.textTheme.headlineMedium),
                  const SizedBox(height: 4),
                  Text(
                    'Where should solves run?',
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 24),
                  SegmentedButton<ConnectionMode>(
                    segments: [
                      ButtonSegment(
                        value: ConnectionMode.local,
                        icon: const Icon(Icons.computer),
                        label: const Text('This computer'),
                        enabled: _localSupported,
                      ),
                      const ButtonSegment(
                        value: ConnectionMode.remote,
                        icon: Icon(Icons.dns_outlined),
                        label: Text('A server'),
                      ),
                    ],
                    selected: {_mode},
                    onSelectionChanged: _connecting
                        ? null
                        : (selection) => setState(() {
                            _mode = selection.first;
                            _error = null;
                          }),
                  ),
                  const SizedBox(height: 24),
                  if (_mode == ConnectionMode.local)
                    Text(
                      'Solves use this computer\'s processor and memory. '
                      'They stop when you close the app and can be resumed later.',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    )
                  else
                    _buildRemoteFields(),
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const Key('connect-button'),
                    onPressed: _connecting ? null : _connect,
                    child: _connecting
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Text(
                            _mode == ConnectionMode.local ? 'Start' : 'Connect',
                          ),
                  ),
                  if (_error == null && lost != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      lost,
                      key: const Key('connection-lost'),
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 16),
                    Text(
                      _error!,
                      key: const Key('connect-error'),
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRemoteFields() {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 3,
                child: TextFormField(
                  key: const Key('host-field'),
                  controller: _hostController,
                  enabled: !_connecting,
                  autocorrect: false,
                  keyboardType: TextInputType.url,
                  decoration: InfoButton.decorate(
                    const InputDecoration(
                      labelText: 'Host',
                      border: OutlineInputBorder(),
                    ),
                    'The name or IP address of the computer the solver '
                    'server runs on, such as 192.168.1.20 or '
                    'solver.example.com.',
                  ),
                  validator: (value) => (value == null || value.trim().isEmpty)
                      ? 'Enter a host name or IP'
                      : null,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: TextFormField(
                  key: const Key('port-field'),
                  controller: _portController,
                  enabled: !_connecting,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  decoration: InfoButton.decorate(
                    const InputDecoration(
                      labelText: 'Port',
                      border: OutlineInputBorder(),
                    ),
                    'The port the server listens on, 1 to 65535. Whoever '
                    'started the server chose it.',
                  ),
                  validator: (value) {
                    final port = int.tryParse(value?.trim() ?? '');
                    return (port == null || port < 1 || port > 65535)
                        ? '1 to 65535'
                        : null;
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          TextFormField(
            key: const Key('password-field'),
            controller: _passwordController,
            enabled: !_connecting,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InfoButton.decorate(
              const InputDecoration(
                labelText: 'Password',
                helperText: 'Leave empty if the server has none.',
                border: OutlineInputBorder(),
              ),
              'The password the server was started with. It keeps others '
              'from using the server. The connection is not encrypted, so '
              'on an untrusted network use a VPN or an SSH tunnel.',
            ),
            onFieldSubmitted: (_) => _connect(),
          ),
          CheckboxListTile(
            key: const Key('remember-password'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Remember password'),
            subtitle: const Text('Kept unencrypted on this device.'),
            value: _rememberPassword,
            onChanged: _connecting
                ? null
                : (v) => _setRememberPassword(v ?? false),
          ),
        ],
      ),
    );
  }
}
