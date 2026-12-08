import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

// ================= AYARLAR (ESP32 ile ayni olmali) =================
const String kHost = '192.168.4.1';
const int kPort = 8080;
const String kRobotSsid = 'Cim_Robot'; // bununla baslayan aglar robot sayilir
const String kRobotPass = 'cim12345';

const kBg = Color(0xFF0B1220);
const kCard = Color(0xFF131D2E);
const kCard2 = Color(0xFF1B2A41);
const kLine = Color(0xFF263754);
const kBlue = Color(0xFF2F80ED);
const kGreen = Color(0xFF27AE60);
const kRed = Color(0xFFE5484D);
const kAmber = Color(0xFFF2B01E);
const kMuted = Color(0xFF8A9BB8);

// ===================== ANDROID KOPRUSU =====================
const MethodChannel _ch = MethodChannel('cim/wifi');

class WifiNet {
  final String ssid;
  final int level;
  final bool secured;
  WifiNet(this.ssid, this.level, this.secured);
  bool get isRobot => ssid.startsWith(kRobotSsid);
}

class Native {
  static Future<bool> permission() async =>
      (await _ch.invokeMethod<bool>('permission')) ?? false;

  static Future<List<WifiNet>> scan() async {
    final r = await _ch.invokeMethod<List<dynamic>>('scan') ?? [];
    final seen = <String>{};
    final list = <WifiNet>[];
    for (final e in r) {
      final m = Map<String, dynamic>.from(e as Map);
      final ssid = (m['ssid'] ?? '') as String;
      if (ssid.isEmpty || !seen.add(ssid)) continue;
      list.add(WifiNet(ssid, (m['level'] ?? -100) as int, m['secured'] == true));
    }
    list.sort((a, b) {
      if (a.isRobot != b.isRobot) return a.isRobot ? -1 : 1;
      return b.level.compareTo(a.level);
    });
    return list;
  }

  static Future<bool> connect(String ssid, String pass) async =>
      (await _ch.invokeMethod<bool>('connect', {'ssid': ssid, 'pass': pass})) ??
      false;

  static Future<void> disconnect() async {
    try {
      await _ch.invokeMethod('disconnect');
    } catch (_) {}
  }

  static Future<void> beep() async {
    try {
      await _ch.invokeMethod('beep');
    } catch (_) {}
  }
}

// ===================== ROBOT BAGLANTISI =====================
enum Link { off, connecting, on }

class Robot extends ChangeNotifier {
  Link link = Link.off;
  int battery = 0;
  int uptime = 0;
  bool bl = false, br = false, bb = false; // BTS surucu durumlari
  bool laserFront = false, laserBack = false;
  bool stopped = false, brush = false;
  String speed = 'M';

  Socket? _sock;
  StreamSubscription<String>? _sub;
  Timer? _ping, _watch, _beep;
  DateTime _lastRx = DateTime.now();

  bool get online => link == Link.on;
  bool get alarm => online && (laserFront || laserBack);

  Future<bool> connect() async {
    _teardown();
    link = Link.connecting;
    notifyListeners();
    try {
      final s = await Socket.connect(kHost, kPort,
          timeout: const Duration(seconds: 5));
      s.setOption(SocketOption.tcpNoDelay, true);
      _sock = s;
      _lastRx = DateTime.now();
      _sub = s
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_onLine, onDone: _lost, onError: (_) => _lost());
      s.done.then((_) => _lost()).catchError((_) => _lost());
      _ping = Timer.periodic(
          const Duration(milliseconds: 400), (_) => _tx('PING'));
      _watch = Timer.periodic(const Duration(seconds: 1), (_) {
        if (DateTime.now().difference(_lastRx) > const Duration(seconds: 3)) {
          _lost();
        }
      });
      link = Link.on;
      notifyListeners();
      return true;
    } catch (_) {
      link = Link.off;
      notifyListeners();
      return false;
    }
  }

  Future<void> disconnect() async {
    _teardown();
    link = Link.off;
    _clearTelemetry();
    _syncBeep();
    notifyListeners();
    await Native.disconnect();
  }

  void _clearTelemetry() {
    bl = br = bb = false;
    laserFront = laserBack = false;
  }

  void _teardown() {
    _ping?.cancel();
    _watch?.cancel();
    _sub?.cancel();
    _sock?.destroy();
    _ping = _watch = null;
    _sub = null;
    _sock = null;
  }

  void _lost() {
    if (link == Link.off) return;
    _teardown();
    link = Link.off;
    _clearTelemetry();
    _syncBeep();
    notifyListeners();
  }

  void _onLine(String line) {
    _lastRx = DateTime.now();
    if (!line.startsWith('ST,')) return;
    final p = line.trim().split(',');
    if (p.length < 12) return;
    battery = int.tryParse(p[1]) ?? battery;
    uptime = int.tryParse(p[2]) ?? uptime;
    bl = p[4] == '1';
    br = p[5] == '1';
    bb = p[6] == '1';
    laserFront = p[7] == '1';
    laserBack = p[8] == '1';
    stopped = p[9] == '1';
    speed = p[10];
    brush = p[11] == '1';
    _syncBeep();
    notifyListeners();
  }

  void _syncBeep() {
    if (alarm && _beep == null) {
      Native.beep();
      _beep = Timer.periodic(const Duration(milliseconds: 450), (_) {
        Native.beep();
        HapticFeedback.vibrate();
      });
    } else if (!alarm) {
      _beep?.cancel();
      _beep = null;
    }
  }

  void _tx(String c) {
    try {
      _sock?.write('$c\n');
    } catch (_) {}
  }

  void cmd(String c) {
    if (online) _tx(c);
  }

  String get uptimeText {
    final h = uptime ~/ 3600;
    final m = ((uptime % 3600) ~/ 60).toString().padLeft(2, '0');
    final s = (uptime % 60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}

final robot = Robot();

// ===================== UYGULAMA =====================
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const CimApp());
}

class CimApp extends StatelessWidget {
  const CimApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Cim Enerji',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          colorSchemeSeed: kBlue,
          scaffoldBackgroundColor: kBg,
        ),
        home: const SplashPage(),
      );
}

class Panel extends StatelessWidget {
  final Widget child;
  final Color? color;
  final Color? border;
  final EdgeInsets padding;
  const Panel(
      {super.key,
      required this.child,
      this.color,
      this.border,
      this.padding = const EdgeInsets.all(14)});
  @override
  Widget build(BuildContext context) => Container(
        width: double.infinity,
        padding: padding,
        decoration: BoxDecoration(
          color: color ?? kCard,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: border ?? kLine),
        ),
        child: child,
      );
}

// ------------------------------------------------ GIRIS EKRANI
class SplashPage extends StatefulWidget {
  const SplashPage({super.key});
  @override
  State<SplashPage> createState() => _SplashPageState();
}

class _SplashPageState extends State<SplashPage> {
  @override
  void initState() {
    super.initState();
    Timer(const Duration(milliseconds: 1800), () {
      if (!mounted) return;
      Navigator.pushReplacement(
          context, MaterialPageRoute(builder: (_) => const HomePage()));
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold(
        body: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.pets, size: 96, color: kAmber),
            SizedBox(height: 6),
            Text('ASLAN',
                style: TextStyle(
                    fontSize: 20, letterSpacing: 8, color: kMuted)),
            SizedBox(height: 28),
            Text('CİM ENERJİ',
                style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 2)),
          ]),
        ),
      );
}

// ------------------------------------------------ ANA EKRAN
class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: robot,
        builder: (context, _) {
          final on = robot.online;
          final lvlColor = robot.battery < 20
              ? kRed
              : (robot.battery < 50 ? kAmber : kGreen);
          return Scaffold(
            appBar: AppBar(
              backgroundColor: kBg,
              title: const Row(children: [
                Icon(Icons.pets, color: kAmber),
                SizedBox(width: 10),
                Text('CİM ENERJİ',
                    style: TextStyle(fontWeight: FontWeight.w800)),
              ]),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: _linkChip(),
                ),
              ],
            ),
            body: ListView(padding: const EdgeInsets.all(14), children: [
              Row(children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52)),
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const ConnectPage())),
                    icon: const Icon(Icons.wifi),
                    label: const Text('Bağlan'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                        backgroundColor: kGreen),
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const ControlPage())),
                    icon: const Icon(Icons.sports_esports),
                    label: const Text('Kontrol'),
                  ),
                ),
              ]),
              const SizedBox(height: 14),
              if (robot.alarm) _alarmBanner(),
              Row(children: [
                Expanded(
                  child: Panel(
                    child: Column(children: [
                      const Text('Pil Seviyesi',
                          style: TextStyle(color: kMuted)),
                      const SizedBox(height: 8),
                      Text(on ? '% ${robot.battery}' : '—',
                          style: const TextStyle(
                              fontSize: 30, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: LinearProgressIndicator(
                          value: on ? robot.battery / 100 : 0,
                          minHeight: 8,
                          color: lvlColor,
                          backgroundColor: kCard2,
                        ),
                      ),
                    ]),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Panel(
                    child: Column(children: [
                      const Text('Çalışma Süresi',
                          style: TextStyle(color: kMuted)),
                      const SizedBox(height: 8),
                      Text(on ? robot.uptimeText : '—',
                          style: const TextStyle(
                              fontSize: 30, fontWeight: FontWeight.w800)),
                      const SizedBox(height: 18),
                    ]),
                  ),
                ),
              ]),
              const SizedBox(height: 12),
              Panel(
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Robot Anlık Durum',
                          style: TextStyle(
                              fontSize: 17, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 8),
                      _statusRow('ESP32', on, on),
                      _statusRow('BTS Sol Motor', on, robot.bl),
                      _statusRow('BTS Sağ Motor', on, robot.br),
                      _statusRow('BTS Fırça Motor', on, robot.bb),
                    ]),
              ),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: _actionBtn(
                      'Fırça ve Su\nÇalıştır',
                      robot.brush ? kGreen : kCard2,
                      on && !robot.stopped ? () => robot.cmd('BR:1') : null),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: _actionBtn(
                      'Fırça ve Su\nDurdur',
                      !robot.brush && on ? kRed : kCard2,
                      on ? () => robot.cmd('BR:0') : null),
                ),
              ]),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: _laserBox('Ön Lazer', robot.laserFront)),
                const SizedBox(width: 12),
                Expanded(child: _laserBox('Arka Lazer', robot.laserBack)),
              ]),
            ]),
          );
        },
      );
}

Widget _linkChip() {
  final (txt, col) = switch (robot.link) {
    Link.on => ('Bağlı', kGreen),
    Link.connecting => ('Bağlanıyor', kAmber),
    Link.off => ('Bağlı değil', kRed),
  };
  return Row(mainAxisSize: MainAxisSize.min, children: [
    Icon(Icons.circle, size: 10, color: col),
    const SizedBox(width: 6),
    Text(txt, style: TextStyle(color: col, fontSize: 13)),
  ]);
}

Widget _alarmBanner() => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Panel(
        color: kRed,
        border: kRed,
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Icon(Icons.warning_amber_rounded),
          const SizedBox(width: 8),
          Text(
            'LAZER ALGILANDI: ${robot.laserFront ? "Ön " : ""}${robot.laserBack ? "Arka" : ""}',
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ]),
      ),
    );

Widget _statusRow(String name, bool linked, bool ok) {
  final Color c = !linked ? kMuted : (ok ? kGreen : kRed);
  final String t = !linked ? 'Bağlantı yok' : (ok ? 'Çalışıyor' : 'Çalışmıyor');
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(children: [
      Icon(!linked ? Icons.remove_circle_outline : (ok ? Icons.check_circle : Icons.cancel),
          color: c, size: 20),
      const SizedBox(width: 10),
      Expanded(child: Text(name)),
      Text(t, style: TextStyle(color: c, fontWeight: FontWeight.w600)),
    ]),
  );
}

Widget _actionBtn(String t, Color c, VoidCallback? f) => SizedBox(
      height: 70,
      child: FilledButton(
        style: FilledButton.styleFrom(
            backgroundColor: c,
            disabledBackgroundColor: kCard2,
            foregroundColor: Colors.white),
        onPressed: f,
        child: Text(t, textAlign: TextAlign.center),
      ),
    );

Widget _laserBox(String t, bool on) => AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      height: 84,
      decoration: BoxDecoration(
        color: on ? kRed : kCard,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: on ? kRed : kLine),
      ),
      alignment: Alignment.center,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(t, style: const TextStyle(fontSize: 16)),
        const SizedBox(height: 4),
        Text(on ? 'ALGILANDI!' : 'Temiz',
            style: TextStyle(
                fontWeight: FontWeight.w800, color: on ? Colors.white : kGreen)),
      ]),
    );

// ------------------------------------------------ BAGLAN EKRANI
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  List<WifiNet> nets = [];
  bool scanning = false;
  bool busy = false;
  String msg = '';

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    setState(() {
      scanning = true;
      msg = '';
    });
    try {
      final ok = await Native.permission();
      if (!ok) {
        if (!mounted) return;
        setState(() {
          scanning = false;
          msg = 'Wi-Fi taraması için konum izni gerekli. Yenile tuşuna basıp izin ver.';
        });
        return;
      }
      final r = await Native.scan();
      if (!mounted) return;
      setState(() {
        nets = r;
        scanning = false;
        if (r.isEmpty) {
          msg = 'Ağ bulunamadı. Telefonda Wi-Fi ve Konum açık olmalı.';
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        scanning = false;
        msg = 'Tarama başarısız. Konum (GPS) ve Wi-Fi açık mı?';
      });
    }
  }

  Future<String?> _askPass(WifiNet n) {
    final c = TextEditingController(text: n.isRobot ? kRobotPass : '');
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(n.ssid),
        content: TextField(
          controller: c,
          obscureText: true,
          decoration: const InputDecoration(labelText: 'Wi-Fi şifresi'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('İptal')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text),
              child: const Text('Bağlan')),
        ],
      ),
    );
  }

  Future<void> _connect(WifiNet n) async {
    if (busy) return;
    String pass = '';
    if (n.secured) {
      final p = await _askPass(n);
      if (p == null || p.isEmpty) return;
      pass = p;
    }
    setState(() {
      busy = true;
      msg = '${n.ssid} ağına bağlanılıyor...\nTelefon onay penceresi çıkarsa "Bağlan"a dokun.';
    });
    final ok = await Native.connect(n.ssid, pass);
    if (!mounted) return;
    if (!ok) {
      setState(() {
        busy = false;
        msg = 'Ağa bağlanılamadı. Şifreyi ve robotun açık olduğunu kontrol et.';
      });
      return;
    }
    setState(() => msg = 'Robota bağlanılıyor...');
    bool linked = false;
    for (var i = 0; i < 5 && !linked; i++) {
      linked = await robot.connect();
      if (!linked) await Future.delayed(const Duration(milliseconds: 800));
    }
    if (!mounted) return;
    if (linked) {
      Navigator.pop(context);
    } else {
      setState(() {
        busy = false;
        msg = 'Ağa bağlandı ama robot bulunamadı. Bu robotun Wi-Fi ağı mı?';
      });
    }
  }

  Widget _signal(int level) {
    final icon = level > -55
        ? Icons.signal_wifi_4_bar
        : (level > -70 ? Icons.network_wifi_3_bar : Icons.network_wifi_1_bar);
    return Icon(icon, color: kMuted);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          backgroundColor: kBg,
          title: const Text('Bağlan'),
          actions: [
            IconButton(
                onPressed: busy ? null : _scan,
                icon: const Icon(Icons.refresh)),
          ],
        ),
        body: Column(children: [
          if (scanning || busy) const LinearProgressIndicator(),
          if (msg.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(14),
              child: Text(msg, textAlign: TextAlign.center),
            ),
          Expanded(
            child: ListView.separated(
              itemCount: nets.length,
              separatorBuilder: (_, __) =>
                  const Divider(height: 1, color: kLine),
              itemBuilder: (_, i) {
                final n = nets[i];
                return ListTile(
                  enabled: !busy,
                  leading: _signal(n.level),
                  title: Text(n.ssid,
                      style: TextStyle(
                          fontWeight:
                              n.isRobot ? FontWeight.w800 : FontWeight.w400,
                          color: n.isRobot ? kAmber : null)),
                  subtitle: Text('${n.level} dBm'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    if (n.isRobot)
                      const Padding(
                        padding: EdgeInsets.only(right: 8),
                        child: Icon(Icons.smart_toy, color: kAmber),
                      ),
                    if (n.secured) const Icon(Icons.lock, size: 18, color: kMuted),
                  ]),
                  onTap: () => _connect(n),
                );
              },
            ),
          ),
        ]),
      );
}

// ------------------------------------------------ KONTROL EKRANI
class HoldButton extends StatefulWidget {
  final String label;
  final IconData icon;
  final bool enabled;
  final VoidCallback onDown;
  final VoidCallback onUp;
  const HoldButton(
      {super.key,
      required this.label,
      required this.icon,
      required this.enabled,
      required this.onDown,
      required this.onUp});
  @override
  State<HoldButton> createState() => _HoldButtonState();
}

class _HoldButtonState extends State<HoldButton> {
  bool _down = false;

  void _set(bool d) {
    if (d && !widget.enabled) return;
    if (_down == d) return;
    setState(() => _down = d);
    d ? widget.onDown() : widget.onUp();
  }

  @override
  void dispose() {
    if (_down) widget.onUp();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) => _set(true),
        onPointerUp: (_) => _set(false),
        onPointerCancel: (_) => _set(false),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 80),
          height: 60,
          decoration: BoxDecoration(
            color: _down ? kBlue : kCard2,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _down ? kBlue : kLine),
          ),
          alignment: Alignment.center,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Icon(widget.icon,
                color: widget.enabled ? Colors.white : kMuted),
            const SizedBox(width: 6),
            Text(widget.label,
                style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: widget.enabled ? Colors.white : kMuted)),
          ]),
        ),
      );
}

class ControlPage extends StatefulWidget {
  const ControlPage({super.key});
  @override
  State<ControlPage> createState() => _ControlPageState();
}

class _ControlPageState extends State<ControlPage> {
  @override
  void dispose() {
    robot.cmd('ML:S');
    robot.cmd('MR:S');
    super.dispose();
  }

  Widget _motor(String title, String code, bool en) => Expanded(
        child: Column(children: [
          Text(title,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          HoldButton(
              label: 'İLERİ',
              icon: Icons.keyboard_arrow_up,
              enabled: en,
              onDown: () => robot.cmd('$code:F'),
              onUp: () => robot.cmd('$code:S')),
          const SizedBox(height: 8),
          HoldButton(
              label: 'GERİ',
              icon: Icons.keyboard_arrow_down,
              enabled: en,
              onDown: () => robot.cmd('$code:B'),
              onUp: () => robot.cmd('$code:S')),
        ]),
      );

  Widget _speed(String t, String code) {
    final sel = robot.speed == code;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: FilledButton(
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            backgroundColor: sel ? kBlue : kCard2,
            disabledBackgroundColor: kCard2,
          ),
          onPressed: robot.online ? () => robot.cmd('SP:$code') : null,
          child: Text(t),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: robot,
        builder: (context, _) {
          final en = robot.online && !robot.stopped;
          return Scaffold(
            appBar: AppBar(
              backgroundColor: kBg,
              title: const Text('Kontrol'),
              actions: [
                Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: _linkChip()),
              ],
            ),
            body: ListView(padding: const EdgeInsets.all(14), children: [
              if (!robot.online)
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Panel(
                    border: kAmber,
                    child: Text(
                        'Robota bağlı değilsin. Önce Bağlan ekranından robotun Wi-Fi ağına bağlan.',
                        textAlign: TextAlign.center),
                  ),
                ),
              if (robot.alarm) _alarmBanner(),
              Row(children: [
                Expanded(
                  child: SizedBox(
                    height: 64,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: kRed,
                          disabledBackgroundColor: kCard2),
                      onPressed: robot.online ? () => robot.cmd('STOP') : null,
                      child: const Text('STOP',
                          style: TextStyle(
                              fontSize: 22, fontWeight: FontWeight.w900)),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SizedBox(
                    height: 64,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor:
                              robot.stopped ? kGreen : kCard2,
                          disabledBackgroundColor: kCard2),
                      onPressed:
                          robot.online ? () => robot.cmd('RESUME') : null,
                      child: const Text('DEVAM',
                          style: TextStyle(
                              fontSize: 22, fontWeight: FontWeight.w900)),
                    ),
                  ),
                ),
              ]),
              if (robot.stopped)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text('Robot durduruldu. Devam için DEVAM\'a bas.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: kAmber)),
                ),
              const SizedBox(height: 18),
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                _motor('Sol Motor', 'ML', en),
                const SizedBox(width: 14),
                _motor('Sağ Motor', 'MR', en),
              ]),
              const SizedBox(height: 18),
              const Center(
                  child: Text('Ortak Buton',
                      style: TextStyle(
                          fontSize: 16, fontWeight: FontWeight.w700))),
              const SizedBox(height: 8),
              HoldButton(
                  label: 'İLERİ',
                  icon: Icons.keyboard_double_arrow_up,
                  enabled: en,
                  onDown: () {
                    robot.cmd('ML:F');
                    robot.cmd('MR:F');
                  },
                  onUp: () {
                    robot.cmd('ML:S');
                    robot.cmd('MR:S');
                  }),
              const SizedBox(height: 8),
              HoldButton(
                  label: 'GERİ',
                  icon: Icons.keyboard_double_arrow_down,
                  enabled: en,
                  onDown: () {
                    robot.cmd('ML:B');
                    robot.cmd('MR:B');
                  },
                  onUp: () {
                    robot.cmd('ML:S');
                    robot.cmd('MR:S');
                  }),
              const SizedBox(height: 18),
              Row(children: [
                _speed('Hız Max', 'H'),
                _speed('Hız Orta', 'M'),
                _speed('Hız Düşük', 'L'),
              ]),
            ]),
          );
        },
      );
}

