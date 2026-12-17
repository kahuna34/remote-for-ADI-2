/// Native platform capabilities are unavailable in the browser.
class Platform {
  static const isAndroid = false,
      isIOS = false,
      isLinux = false,
      isMacOS = false,
      isWindows = false;
  static const localHostname = 'Browser',
      resolvedExecutable = '',
      pathSeparator = '/';
}
