import 'dart:io';

import 'package:adi2_remote/host/host_protocol.dart';

/// Private host identity, created on first enable and never silently replaced.
/// Native certificate generators avoid shipping a private key or an OpenSSL
/// binary. Windows uses the OS certificate provider; Unix uses openssl.
class BrowserCertificate {
  BrowserCertificate(this.directory);
  final Directory directory;

  static Directory get dataDirectory {
    final env = Platform.environment;
    final home = env['HOME'];
    final base = Platform.isWindows
        ? env['LOCALAPPDATA']
        : Platform.isMacOS
        ? (home == null ? null : '$home/Library/Application Support')
        : env['XDG_DATA_HOME'] ?? (home == null ? null : '$home/.local/share');
    if (base == null) throw StateError('Host data directory unavailable');
    return Directory('$base/Remote for ADI-2 Host/browser');
  }

  Future<void> _run(String command, List<String> arguments) async {
    final result = await Process.run(command, arguments);
    // Never log stdout/stderr: certificate tools can include key material.
    if (result.exitCode != 0) {
      throw StateError('Certificate setup failed ($command)');
    }
  }

  Future<void> _protect(String path, {bool folder = false}) async {
    if (Platform.isWindows) {
      final identity =
          '${Platform.environment['USERDOMAIN']}\\${Platform.environment['USERNAME']}';
      await _run('icacls.exe', [
        path,
        '/inheritance:r',
        '/grant:r',
        '$identity:${folder ? '(OI)(CI)' : ''}F',
      ]);
    } else {
      await _run('chmod', [folder ? '700' : '600', path]);
    }
  }

  Future<SecurityContext> load(List<String> addresses, String hostname) async {
    await directory.create(recursive: true);
    await _protect(directory.path, folder: true);
    final cert = File('${directory.path}/certificate.pem');
    final key = File('${directory.path}/private-key.pem');
    final pfx = File('${directory.path}/identity.pfx');
    final passwordFile = File('${directory.path}/password');
    final context = SecurityContext();
    if (Platform.isWindows) {
      if (!await pfx.exists()) {
        if (await passwordFile.exists()) {
          throw StateError('Incomplete browser identity');
        }
        final password = randomToken();
        await passwordFile.writeAsString(password, flush: true);
        await _protect(passwordFile.path);
        final script = File('${directory.path}/create.ps1');
        // Arguments are separate process arguments, never interpolated code.
        await script.writeAsString(r'''
param([string]$Destination, [string]$Password, [string]$Names)
$ErrorActionPreference = 'Stop'
$cert = $null
try {
  $san = '2.5.29.17={text}' + $Names
  $cert = New-SelfSignedCertificate -Subject 'CN=Remote for ADI-2 Host' -CertStoreLocation 'Cert:\CurrentUser\My' -KeyAlgorithm RSA -KeyLength 3072 -HashAlgorithm SHA256 -KeyExportPolicy Exportable -NotAfter (Get-Date).AddYears(10) -TextExtension @($san, '2.5.29.37={text}1.3.6.1.5.5.7.3.1')
  Export-PfxCertificate -Cert $cert -FilePath $Destination -Password (ConvertTo-SecureString $Password -AsPlainText -Force) | Out-Null
} finally {
  if ($null -ne $cert) { Remove-Item -LiteralPath ('Cert:\CurrentUser\My\' + $cert.Thumbprint) -DeleteKey }
}
''');
        await _protect(script.path);
        final names = [
          for (final ip in addresses) 'IPAddress=$ip',
          'DNS=${_safeHostname(hostname)}',
        ].join('&');
        try {
          await _run('powershell.exe', [
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy',
            'Bypass',
            '-File',
            script.path,
            pfx.path,
            password,
            names,
          ]);
          await _protect(pfx.path);
        } finally {
          await script.delete();
        }
      }
      await _protect(pfx.path);
      await _protect(passwordFile.path);
      final password = await passwordFile.readAsString();
      context.useCertificateChain(pfx.path, password: password);
      context.usePrivateKey(pfx.path, password: password);
    } else {
      if (!await cert.exists() && !await key.exists()) {
        final config = File('${directory.path}/openssl.cnf');
        final san = [
          for (final ip in addresses) 'IP:$ip',
          'DNS:${_safeHostname(hostname)}',
        ].join(',');
        await config.writeAsString(
          '[req]\nprompt=no\ndistinguished_name=dn\nx509_extensions=ext\n[dn]\nCN=Remote for ADI-2 Host\n[ext]\nsubjectAltName=$san\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\n',
        );
        await _protect(config.path);
        try {
          await _run('openssl', [
            'req',
            '-x509',
            '-newkey',
            'rsa:3072',
            '-sha256',
            '-nodes',
            '-days',
            '3650',
            '-config',
            config.path,
            '-keyout',
            key.path,
            '-out',
            cert.path,
          ]);
        } finally {
          if (await key.exists()) await _protect(key.path);
          await config.delete();
        }
      }
      if (!await cert.exists() || !await key.exists()) {
        throw StateError('Incomplete browser identity');
      }
      await _protect(key.path);
      await _protect(cert.path);
      context.useCertificateChain(cert.path);
      context.usePrivateKey(key.path);
    }
    return context;
  }

  String _safeHostname(String hostname) {
    if (!RegExp(r'^[A-Za-z0-9][A-Za-z0-9.-]{0,252}$').hasMatch(hostname)) {
      throw StateError('Invalid host name for certificate');
    }
    return hostname;
  }
}
