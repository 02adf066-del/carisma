import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bluetooth_serial_plus/flutter_bluetooth_serial_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:installed_apps/installed_apps.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'com.carisma.audio',
    androidNotificationChannelName: 'Carisma Müzik',
    androidNotificationOngoing: true,
  );
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  runApp(const CarismaApp());
}

class CarismaApp extends StatelessWidget {
  const CarismaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(scaffoldBackgroundColor: Colors.black),
      home: const CarDashboardScreen(),
    );
  }
}

class CarDashboardScreen extends StatefulWidget {
  const CarDashboardScreen({super.key});

  @override
  State<CarDashboardScreen> createState() => _CarDashboardScreenState();
}

class _CarDashboardScreenState extends State<CarDashboardScreen>
    with TickerProviderStateMixin {
  final AudioPlayer _audio = AudioPlayer();
  StreamSubscription<PlayerState>? _audioSub;
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration?>? _durSub;
  StreamSubscription<int?>? _idxSub;
  List<File> _tracks = [];
  int _trackIndex = -1;
  bool _isPlaying = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;

  BluetoothConnection? _obd;
  StreamSubscription<Uint8List>? _obdSub;
  bool _obdOk = false, _connecting = false;
  String _obdStatus = "OBD Aranıyor";
  int _speed = 0, _rpm = 0, _temp = 0, _load = 0;
  double _stft = 0.0, _ltft = 0.0;
  String _volt = "0.0 V", _clock = "", _date = "";
  int _manifold = 0, _throttle = 0, _intakeTemp = 0, _fuelLevel = 0;
  double _maf = 0.0, _timingAdvance = 0.0;

  String _buf = "", _lastCmd = "", _dtcBuf = "";
  Timer? _pollTimer, _reconnTimer, _clockTimer;
  int _pollIdx = 0, _pSpeed = 0, _pRpm = 0, _pTemp = 0, _pLoad = 0;
  double _pStft = 0.0, _pLtft = 0.0;
  String _pVolt = "0.0 V";
  int _pManifold = 0, _pThrottle = 0, _pIntakeTemp = 0, _pFuelLevel = 0;
  double _pMaf = 0.0, _pTimingAdvance = 0.0;
  List<String> _dtcs = [];
  bool _polling = false, _dtcReading = false;
  int _failCount = 0;
  bool _isCan = false;
  Completer<String>? _pending;
  Future<void> _lock = Future.value();

  String _customText = "MITSUBISHI CARISMA";
  int _textStyleIdx = 0, _textColorIdx = 0, _teamIdx = 0;
  String _carState = "closed";
  Color _carColorValue = Colors.transparent;
  Color _themeColorValue = const Color(0xFF66D9FF);
  bool _showObdPanel = false;
  String? _screensaverAsset;
  String? _lastKey;
  Timer? _lastKeyTimer;

  late AnimationController _waveCtrl;
  late AnimationController _saverCtrl;
  late Animation<double> _waveAnim;
  late Animation<double> _saverAnim;

  static const Color _softLineColor = Color(0xFF335566);

  final List<Map<String, dynamic>> _teams = [
    {'name': 'Beşiktaş', 'asset': 'assets/bjk_logo.png'},
    {'name': 'Galatasaray', 'asset': 'assets/gs_logi.png'},
    {'name': 'Fenerbahçe', 'asset': 'assets/fb_logo.png'},
  ];

  Color get _accentColor => _themeColorValue;
  Color get _carColor => _carColorValue;
  
@override
void initState() {
  super.initState();
  HardwareKeyboard.instance.addHandler(_onHardwareKey);
  _loadPrefs();
  _updateClock();
  _clockTimer =
      Timer.periodic(const Duration(seconds: 1), (_) => _updateClock());
  _startServices();
  _audioSub = _audio.playerStateStream.listen((st) {
    if (mounted) setState(() => _isPlaying = st.playing);
  });
  _idxSub = _audio.currentIndexStream.listen((i) {
    if (i != null && mounted) setState(() => _trackIndex = i);
  });
  _posSub = _audio.positionStream.listen((pos) {
    if (mounted && pos.inSeconds != _position.inSeconds) {
      setState(() => _position = pos);
    }
  });
  _durSub = _audio.durationStream.listen((dur) {
    if (mounted) setState(() => _duration = dur ?? Duration.zero);
  });

  _waveCtrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  )..repeat(reverse: true);
  _waveAnim = CurvedAnimation(parent: _waveCtrl, curve: Curves.easeInOut);

  _saverCtrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 3),
  )..repeat(reverse: true);
  _saverAnim = CurvedAnimation(parent: _saverCtrl, curve: Curves.easeInOut);
}

@override
void dispose() {
  _pollTimer?.cancel();
  _reconnTimer?.cancel();
  _clockTimer?.cancel();
  _audioSub?.cancel();
  _posSub?.cancel();
  _durSub?.cancel();
  _idxSub?.cancel();
  _obdSub?.cancel();
  _waveCtrl.dispose();
  HardwareKeyboard.instance.removeHandler(_onHardwareKey);
  _lastKeyTimer?.cancel();
  _saverCtrl.dispose();
  _audio.dispose();
  _obd?.close().catchError((_) {});
  super.dispose();
}

Future<void> _loadPrefs() async {
  final sp = await SharedPreferences.getInstance();
  if (!mounted) return;
  setState(() {
    _customText = sp.getString('custom_text') ?? "MITSUBISHI CARISMA";
    _textStyleIdx = sp.getInt('text_style_idx') ?? 0;
    _textColorIdx = sp.getInt('text_color_idx') ?? 0;
    _teamIdx = (sp.getInt('team_idx') ?? 0) % _teams.length;
    final cc = sp.getInt('car_color_value') ?? 0;
    if (cc != 0) _carColorValue = Color(cc);
    final tc = sp.getInt('theme_color_value') ?? 0xFF66D9FF;
    _themeColorValue = Color(tc);
  });
}

void _updateClock() {
  final now = DateTime.now();
  const months = [
    "Ocak", "Şubat", "Mart", "Nisan", "Mayıs", "Haziran",
    "Temmuz", "Ağustos", "Eylül", "Ekim", "Kasım", "Aralık"
  ];
  const days = [
    "Pazartesi", "Salı", "Çarşamba", "Perşembe",
    "Cuma", "Cumartesi", "Pazar"
  ];
  final t =
      "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}";
  final d = "${now.day} ${months[now.month - 1]} ${days[now.weekday - 1]}";
  if (mounted && (t != _clock || d != _date)) {
    setState(() {
      _clock = t;
      _date = d;
    });
  }
}
  Future<void> _startServices() async {
  final perms = <Permission>[
    Permission.audio,
    Permission.bluetoothConnect,
    Permission.bluetoothScan,
    Permission.locationWhenInUse,
    Permission.notification,
  ];
  if (await Permission.storage.isDenied) perms.add(Permission.storage);
  if (await Permission.manageExternalStorage.isDenied) {
    perms.add(Permission.manageExternalStorage);
  }
  await perms.request();

  await _scanAudioFiles();
  await _initObdLink();
  _reconnTimer = Timer.periodic(const Duration(seconds: 5), (_) {
    if (!_obdOk && !_connecting) _initObdLink();
  });
}

Future<void> _openBtAudio() async {
  await _audio.pause().catchError((_) {});
  final apps = await InstalledApps.getInstalledApps(true, false);
  for (final a in apps) {
    if (RegExp(r'bt\s*music|bluetooth|btmusic|a2dp', caseSensitive: false)
        .hasMatch("${a.name} ${a.packageName}")) {
      await InstalledApps.startApp(a.packageName);
      return;
    }
  }
  if (mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Bluetooth ses uygulaması bulunamadı")),
    );
  }
}

Future<void> _initObdLink() async {
  if (_connecting) return;
  _connecting = true;
  try {
    await _obdSub?.cancel();
    await _obd?.close().catchError((_) {});
    _obd = null;

    final sp = await SharedPreferences.getInstance();
    String? mac = sp.getString('obd_mac_address');
    if (mac == null && sp.getBool('obd_no_auto') != true) {
      for (final d in await FlutterBluetoothSerial.instance.getBondedDevices()) {
        if (RegExp(r'OBD|ELM|V-LINK', caseSensitive: false)
            .hasMatch(d.name ?? '')) {
          mac = d.address;
          await sp.setString('obd_mac_address', mac);
          break;
        }
      }
    }

    if (mac == null) {
      if (mounted) setState(() => _obdStatus = "Cihaz Seç");
      return;
    }

    if (mounted) setState(() => _obdStatus = "Bağlanıyor...");
    _obd = await BluetoothConnection.toAddress(mac);
    if (mounted) {
      setState(() {
        _obdOk = true;
        _obdStatus = "OBD Bağlı";
      });
    }

    _obdSub = _obd!.input!.listen(_handleIncoming);
    _obdSub?.onDone(() {
      if (mounted) {
        setState(() {
          _obdOk = false;
          _obdStatus = "Koptu";
        });
      }
      _pollTimer?.cancel();
      _obd = null;
    });

    await _writeObd("ATZ", timeoutMs: 3000);
    for (final c in ["ATE0", "ATL0", "ATS1", "ATH0", "ATSP0"]) {
      await _writeObd(c, timeoutMs: 1500);
    }
    await _writeObd("0100", timeoutMs: 9000);
    final pn = (await _writeObd("ATDPN"))
        .replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
    final digit = (pn.length > 1 && pn.startsWith('A')) ? pn[1] : pn;
    _isCan = digit.length == 1 && "6789".contains(digit);

    const slow = [
      "0105", "0104", "0106", "0107", "010B", "010E",
      "010F", "0110", "0111", "012F", "ATRV"
    ];
    // Hız ve devir her turda, diğerleri sırayla sorulur
    final q = <String>[];
    for (final s in slow) {
      q.addAll(["010D", "010C", s]);
    }
    _failCount = 0;
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 80), (_) async {
      if (!_obdOk || _polling) return;
      _polling = true;
      try {
        final cmd = q[_pollIdx++ % q.length];
        final raw = await _writeObd(cmd);
        if (raw.isEmpty) {
          if (++_failCount >= 10) _dropObd();
        } else {
          _failCount = 0;
          _decodeObd(cmd, raw);
        }
        if (mounted) {
          setState(() {
            _speed = _pSpeed;
            _rpm = _pRpm;
            _temp = _pTemp;
            _load = _pLoad;
            _stft = _pStft;
            _ltft = _pLtft;
            _volt = _pVolt;
            _manifold = _pManifold;
            _throttle = _pThrottle;
            _intakeTemp = _pIntakeTemp;
            _maf = _pMaf;
            _timingAdvance = _pTimingAdvance;
            _fuelLevel = _pFuelLevel;
          });
        }
      } finally {
        _polling = false;
      }
    });
  } catch (e) {
    debugPrint("OBD init hatası: $e");
    if (mounted) {
      setState(() {
        _obdOk = false;
        _obdStatus = "Bekleniyor";
      });
    }
  } finally {
    _connecting = false;
  }
}

Future<String> _writeObd(String cmd, {int timeoutMs = 1500}) {
  final run = _lock.then((_) => _sendObd(cmd, timeoutMs));
  _lock = run.then((_) {}, onError: (_) {});
  return run;
}

Future<String> _sendObd(String cmd, int timeoutMs) async {
  final o = _obd;
  if (o == null || !o.isConnected) return "";
  _buf = "";
  _lastCmd = cmd;
  final c = Completer<String>();
  _pending = c;
  try {
    o.output.add(Uint8List.fromList(utf8.encode("$cmd\r")));
    await o.output.allSent;
    return await c.future
        .timeout(Duration(milliseconds: timeoutMs), onTimeout: () => "");
  } catch (_) {
    return "";
  } finally {
    if (identical(_pending, c)) _pending = null;
  }
}

void _dropObd() {
  _pollTimer?.cancel();
  _obdSub?.cancel();
  _obd?.close().catchError((_) {});
  _obd = null;
  if (mounted) {
    setState(() {
      _obdOk = false;
      _obdStatus = "Koptu";
    });
  }
}

Future<void> _readDtcs() async {
  if (!_obdOk) return;
  final raw = await _writeObd("03", timeoutMs: 4000);
  _decodeDtcs(raw);
}

void _handleIncoming(Uint8List data) {
  _buf += utf8.decode(data, allowMalformed: true);
  if (!_buf.contains('>')) return;
  final raw = _buf;
  _buf = "";
  final c = _pending;
  if (c != null && !c.isCompleted) c.complete(raw);
}

// Cevaptan sadece hex baytlarını çıkarır (SEARCHING..., NO DATA vb. atılır)
List<String> _hexBytes(String raw) {
  final out = <String>[];
  for (var line in raw.split(RegExp(r'[\r\n]+'))) {
    line = line.replaceAll('>', '').trim();
    if (line.isEmpty) continue;
    line = line.replaceFirst(RegExp(r'^[0-9A-Fa-f]:\s*'), '');
    if (RegExp(r'^[0-9A-Fa-f]{3}$').hasMatch(line)) continue;
    if (RegExp(r'[^0-9A-Fa-f\s]').hasMatch(line)) continue;
    out.addAll(line
        .split(RegExp(r'\s+'))
        .where((x) => x.length == 2)
        .map((x) => x.toUpperCase()));
  }
  return out;
}

void _decodeObd(String cmd, String raw) {
  if (cmd == "ATRV") {
    final v =
        RegExp(r'(\d+(?:\.\d+)?)\s*V', caseSensitive: false).firstMatch(raw);
    if (v != null) _pVolt = "${v.group(1)} V";
    return;
  }
  final b = _hexBytes(raw);
  int? pid(String id, [int o = 0]) {
    for (int i = 0; i < b.length - 1; i++) {
      if (b[i] == "41" && b[i + 1] == id && i + 2 + o < b.length) {
        return int.tryParse(b[i + 2 + o], radix: 16);
      }
    }
    return null;
  }

  final s = pid("0D");
  if (s != null) _pSpeed = s;
  final r1 = pid("0C", 0), r2 = pid("0C", 1);
  if (r1 != null && r2 != null) _pRpm = ((r1 * 256) + r2) ~/ 4;
  final t = pid("05");
  if (t != null) _pTemp = t - 40;
  final l = pid("04");
  if (l != null) _pLoad = (l * 100) ~/ 255;
  final st = pid("06");
  if (st != null) _pStft = ((st - 128) * 100.0) / 128.0;
  final lt = pid("07");
  if (lt != null) _pLtft = ((lt - 128) * 100.0) / 128.0;
  final mp = pid("0B");
  if (mp != null) _pManifold = mp;
  final tp = pid("11");
  if (tp != null) _pThrottle = (tp * 100) ~/ 255;
  final it = pid("0F");
  if (it != null) _pIntakeTemp = it - 40;
  final m1 = pid("10", 0), m2 = pid("10", 1);
  if (m1 != null && m2 != null) _pMaf = ((m1 * 256) + m2) / 100.0;
  final ta = pid("0E");
  if (ta != null) _pTimingAdvance = (ta / 2.0) - 64.0;
  final fl = pid("2F");
  if (fl != null) _pFuelLevel = (fl * 100) ~/ 255;
}

void _decodeDtcs(String raw) {
  final hex = _hexBytes(raw);
  final res = <String>[];
  int i = hex.indexOf("43");
  if (i >= 0) {
    i += 1;
    if (_isCan && i < hex.length) i += 1; // CAN: kod sayısı baytı
    while (i + 1 < hex.length) {
      final a = int.tryParse(hex[i], radix: 16) ?? 0;
      final b = int.tryParse(hex[i + 1], radix: 16) ?? 0;
      i += 2;
      if (a == 0 && b == 0) break;
      final letter = "PCBU"[a >> 6];
      final d1 = (a >> 4) & 0x03;
      final d2 = (a & 0x0F).toRadixString(16).toUpperCase();
      final rest = b.toRadixString(16).toUpperCase().padLeft(2, '0');
      res.add("$letter$d1$d2$rest");
    }
  }
  if (mounted) setState(() => _dtcs = res);
}
  Future<void> _scanAudioFiles() async {
  final Map<String, File> out = {};
  final re = RegExp(r'\.(mp3|m4a|wav|flac)$', caseSensitive: false);
  for (final p in [
    '/storage/emulated/0/Music',
    '/storage/emulated/0/Download',
    '/storage/emulated/0',
  ]) {
    try {
      final d = Directory(p);
      if (!await d.exists()) continue;
      await for (final f in d
          .list(recursive: p != '/storage/emulated/0', followLinks: false)
          .handleError((_) {})) {
        if (f is File && re.hasMatch(f.path)) out[f.path] = f;
      }
    } catch (e) {
      debugPrint("Tarama hatası ($p): $e");
    }
  }
  final list = out.values.toList()
    ..sort((a, b) => a.path.toLowerCase().compareTo(b.path.toLowerCase()));
  if (mounted) setState(() => _tracks = list);
  await _buildPlaylist();
}

Future<void> _buildPlaylist() async {
  if (_tracks.isEmpty) return;
  try {
    final src = ConcatenatingAudioSource(
      useLazyPreparation: true,
      children: [
        for (final f in _tracks)
          AudioSource.uri(
            Uri.file(f.path),
            tag: MediaItem(
              id: f.path,
              title: f.path
                  .split('/')
                  .last
                  .replaceAll(
                      RegExp(r'\.(mp3|m4a|wav|flac)$', caseSensitive: false),
                      ''),
            ),
          ),
      ],
    );
    await _audio.setAudioSource(src, preload: false);
    await _audio.setLoopMode(LoopMode.all);
  } catch (e) {
    debugPrint("Liste hatası: $e");
  }
}

Future<void> _playTrack(int idx) async {
  if (_tracks.isEmpty) return;
  final n = idx < 0 ? _tracks.length - 1 : idx % _tracks.length;
  try {
    await _audio.seek(Duration.zero, index: n);
    _audio.play();
  } catch (e) {
    debugPrint("Çalma hatası: $e");
  }
}

TextStyle _getCustomTextStyle() {
  const colors = [
    Color(0xFF66D9FF),
    Colors.white,
    Colors.lightGreenAccent,
    Colors.amberAccent,
    Colors.purpleAccent,
  ];
  final c = colors[_textColorIdx % colors.length];
  switch (_textStyleIdx % 4) {
    case 1:
      return TextStyle(
          fontSize: 16,
          fontStyle: FontStyle.italic,
          fontWeight: FontWeight.w900,
          letterSpacing: 3,
          color: c);
    case 2:
      return TextStyle(
          fontSize: 15,
          fontFamily: 'monospace',
          fontWeight: FontWeight.bold,
          letterSpacing: 2,
          color: c);
    case 3:
      return TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w300,
          letterSpacing: 5,
          color: c);
    default:
      return TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w900,
          letterSpacing: 2,
          color: c);
  }
}

void _editCustomText() {
  final ctrl = TextEditingController(text: _customText);
  showDialog(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        backgroundColor: Colors.black,
        title: Text("Özel Yazı & Stil",
            style: TextStyle(color: _accentColor)),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: ctrl,
            style: const TextStyle(color: Colors.white),
            decoration:
                const InputDecoration(hintText: "Örn: MITSUBISHI CARISMA"),
          ),
          const SizedBox(height: 10),
          Wrap(spacing: 6, children: [
            _presetChip("CARISMA", ctrl, setDialogState),
            _presetChip("MITSUBISHI", ctrl, setDialogState),
            _presetChip("İyi Yolculuklar", ctrl, setDialogState),
          ]),
          const SizedBox(height: 10),
          Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
            ElevatedButton(
              onPressed: () {
                setDialogState(() => _textStyleIdx = (_textStyleIdx + 1) % 4);
                setState(() {});
              },
              child: const Text("Yazı Tipi"),
            ),
            ElevatedButton(
              onPressed: () {
                setDialogState(
                    () => _textColorIdx = (_textColorIdx + 1) % 5);
                setState(() {});
              },
              child: const Text("Renk"),
            ),
          ]),
        ]),
        actions: [
          TextButton(
            onPressed: () async {
              final sp = await SharedPreferences.getInstance();
              await sp.setString('custom_text', ctrl.text);
              await sp.setInt('text_style_idx', _textStyleIdx);
              await sp.setInt('text_color_idx', _textColorIdx);
              if (mounted) {
                setState(() => _customText = ctrl.text);
                Navigator.pop(context);
              }
            },
            child: Text("Kaydet", style: TextStyle(color: _accentColor)),
          ),
        ],
      ),
    ),
  ).then((_) => Future.delayed(
      const Duration(milliseconds: 400), ctrl.dispose));
}

Widget _presetChip(String label, TextEditingController ctrl,
    StateSetter setDialogState) {
  return ActionChip(
    backgroundColor: _accentColor.withValues(alpha: 0.15),
    label: Text(label, style: const TextStyle(fontSize: 11, color: Colors.white)),
    onPressed: () {
      ctrl.text = label;
      setDialogState(() {});
    },
  );
}

String _carAsset(String state) {
  switch (state) {
    case "door":
      return 'assets/önkapi.png';
    case "door2":
      return 'assets/arkakapi.png';
    case "hood":
      return 'assets/kaput.png';
    case "trunk":
      return 'assets/bagaj.png';
    default:
      return 'assets/carisma.png';
  }
}
  
void _showColorWheelDialog({required bool isCarColor}) {
  Color currentColor = isCarColor ? _carColorValue : _themeColorValue;
  if (currentColor == Colors.transparent) {
    currentColor = const Color(0xFF66D9FF);
  }
  final hsv0 = HSVColor.fromColor(currentColor);
  double hue = hsv0.hue, sat = hsv0.saturation, val = hsv0.value;

  final oldCar = _carColorValue;
  final oldTheme = _themeColorValue;

  showDialog(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) {
        Color current() => HSVColor.fromAHSV(1.0, hue, sat, val).toColor();

        void applyPreview() {
          final c = current();
          setState(() {
            if (isCarColor) {
              _carColorValue = c;
            } else {
              _themeColorValue = c;
            }
          });
        }

        void pick(Offset local) {
          final dx = local.dx - 100;
          final dy = local.dy - 100;
          final dist = math.sqrt(dx * dx + dy * dy);
          setDialogState(() {
            sat = (dist / 100.0).clamp(0.0, 1.0).toDouble();
            hue = ((math.atan2(dy, dx) * 180 / math.pi) + 360) % 360;
          });
          applyPreview();
        }
        final selectedColor = current();

        return AlertDialog(
          backgroundColor: Colors.black,
          title: Row(
            children: [
              Icon(isCarColor ? Icons.directions_car : Icons.format_paint,
                  color: selectedColor, size: 20),
              const SizedBox(width: 8),
              Text(
                isCarColor ? "Araba Rengi" : "Tema Rengi",
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
            ],
          ),
          content: SizedBox(
            width: 260,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 200,
                  height: 200,
                  child: GestureDetector(
                    onTapDown: (d) => pick(d.localPosition),
                    onPanStart: (d) => pick(d.localPosition),
                    onPanUpdate: (d) => pick(d.localPosition),
                    child: CustomPaint(
                      painter: _ColorWheelPainter(hue: hue, sat: sat),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Text("Parlaklık",
                        style: TextStyle(color: Colors.white70, fontSize: 11)),
                    Expanded(
                      child: Slider(
                        value: val,
                        min: 0.0,
                        max: 1.0,
                        activeColor: selectedColor,
                        onChanged: (v) {
                          setDialogState(() => val = v);
                          applyPreview();
                        },
                      ),
                    ),
                  ],
                ),
                Container(
                  width: 60,
                  height: 30,
                  decoration: BoxDecoration(
                    color: selectedColor,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.white54, width: 2),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                setState(() {
                  _carColorValue = oldCar;
                  _themeColorValue = oldTheme;
                });
                Navigator.pop(ctx);
              },
              child: const Text("İptal",
                  style: TextStyle(color: Colors.white54)),
            ),
            TextButton(
              onPressed: () async {
                final sp = await SharedPreferences.getInstance();
                if (isCarColor) {
                  await sp.setInt('car_color_value', 0);
                } else {
                  await sp.setInt('theme_color_value', 0xFF66D9FF);
                }
                if (!mounted) return;
                setState(() {
                  if (isCarColor) {
                    _carColorValue = Colors.transparent;
                  } else {
                    _themeColorValue = const Color(0xFF66D9FF);
                  }
                });
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: Text(isCarColor ? "Orijinal" : "Varsayılan",
                  style: const TextStyle(color: Colors.orangeAccent)),
            ),
            TextButton(
              onPressed: () async {
                final sp = await SharedPreferences.getInstance();
                if (isCarColor) {
                  await sp.setInt('car_color_value', selectedColor.toARGB32());
                } else {
                  await sp.setInt(
                      'theme_color_value', selectedColor.toARGB32());
                }
                if (!mounted) return;
                setState(() {
                  if (isCarColor) {
                    _carColorValue = selectedColor;
                  } else {
                    _themeColorValue = selectedColor;
                  }
                });
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: Text("Uygula",
                  style: TextStyle(
                      color: _accentColor, fontWeight: FontWeight.bold)),
            ),
          ],
        );
      },
    ),
  );
}

Widget _screensaverView() {
  return GestureDetector(
    onTap: () {
      setState(() => _screensaverAsset = null);
    },
    behavior: HitTestBehavior.opaque,
    child: Container(
      color: Colors.black,
      child: Stack(
        children: [
          Center(
            child: AnimatedBuilder(
              animation: _saverAnim,
              builder: (context, child) {
                final wave = math.sin(_saverAnim.value * math.pi * 2);
                return Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.identity()
                    ..setEntry(3, 2, 0.002)
                    ..rotateZ(wave * 0.04)
                    ..scale(1.0 + wave * 0.04),
                  child: child,
                );
              },
              child: Padding(
                padding: const EdgeInsets.only(bottom: 60),
                child: Opacity(
                  opacity: 0.85,
                  child: Image.asset(
                    _screensaverAsset!,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => Icon(
                        Icons.flag,
                        size: 200,
                        color: _accentColor),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 30,
            child: Column(
              children: [
                Text(_clock,
                    style: const TextStyle(
                        fontSize: 56,
                        fontWeight: FontWeight.w900,
                        color: Colors.white,
                        height: 1.0)),
                const SizedBox(height: 6),
                Text(_date,
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        color: _accentColor)),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

Widget _bmwGaugePanel() {
  return LayoutBuilder(
    builder: (context, constraints) {
      return Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _CapsulePainter(
                speedRatio: (_speed / 240).clamp(0.0, 1.0),
                rpmRatio: (_rpm / 8000).clamp(0.0, 1.0),
                accentColor: _accentColor,
                lineColor: _softLineColor,
              ),
            ),
          ),
          Positioned(
            left: 0,
            top: 0,
            bottom: 0,
            width: constraints.maxWidth * 0.32,
            child: Stack(
              children: [
                Positioned.fill(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text("$_speed",
                            style: const TextStyle(
                                fontSize: 120,
                                fontWeight: FontWeight.w900,
                                color: Colors.white,
                                height: 1.0)),
                      ),
                      Text("km/h",
                          style: TextStyle(
                              fontSize: 24,
                              fontWeight: FontWeight.bold,
                              color: _accentColor)),
                      const SizedBox(height: 10),
                      Container(height: 2, width: 120, color: _softLineColor),
                    ],
                  ),
                ),
                Positioned(
                  top: 22,
                  left: 24,
                  child: _cornerStat(Icons.thermostat, "$_temp°C",
                      _temp >= 105 ? Colors.redAccent : Colors.white),
                ),
                Positioned(
                  top: 22,
                  right: 24,
                  child: _cornerStat(Icons.engineering, "%$_load", Colors.white),
                ),
              ],
            ),
          ),
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: constraints.maxWidth * 0.32,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text("${(_rpm / 1000).toStringAsFixed(1)}",
                      style: const TextStyle(
                          fontSize: 120,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                          height: 1.0)),
                ),
                Text("x1000/min",
                    style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: _accentColor)),
                const SizedBox(height: 14),
                Container(height: 2, width: 100, color: _softLineColor),
                const SizedBox(height: 10),
                Text("$_volt • STFT ${_stft.toStringAsFixed(0)}%",
                    style: const TextStyle(
                        fontSize: 15, color: Colors.white70)),
              ],
            ),
          ),
          Positioned.fill(
  child: Column(
    children: [
      const SizedBox(height: 8),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _showObdBtModal,
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Icon(
                _obdOk ? Icons.link : Icons.link_off,
                size: 16,
                color: _obdOk
                    ? Colors.greenAccent
                    : (_connecting
                        ? Colors.amberAccent
                        : Colors.redAccent),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(_clock,
              style: const TextStyle(
                  fontSize: 34,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  height: 1.0)),
        ],
      ),
      Text(_date,
          style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: _accentColor)),
      const SizedBox(height: 4),
      GestureDetector(
        onTap: _editCustomText,
        child: Text(_customText,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: _getCustomTextStyle()),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: GestureDetector(
            onTap: () {
              setState(() {
                const states = ["closed", "door", "door2", "hood", "trunk"];
                final idx = states.indexOf(_carState);
                _carState = states[(idx + 1) % states.length];
              });
            },
            onDoubleTap: () {
              setState(() => _carState = "closed");
            },
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 400),
              child: Image.asset(
                _carAsset(_carState),
                key: ValueKey(_carState),
                width: 280,
                height: 180,
                fit: BoxFit.contain,
                color: _carColorValue == Colors.transparent
                    ? null
                    : _carColorValue,
                colorBlendMode: BlendMode.modulate,
                errorBuilder: (_, __, ___) => Icon(
                    Icons.directions_car,
                    size: 80,
                    color: _accentColor),
              ),
            ),
          ),
        ),
      ),
      GestureDetector(
        onTap: _showSongsModal,
        child: Container(
          padding: const EdgeInsets.symmetric(
              horizontal: 12, vertical: 3),
          decoration: BoxDecoration(
              color: Colors.white10,
              borderRadius: BorderRadius.circular(12)),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.music_note,
                    size: 14, color: _accentColor),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                      (_trackIndex >= 0 &&
                              _trackIndex < _tracks.length)
                          ? _tracks[_trackIndex]
                              .path
                              .split('/')
                              .last
                              .replaceAll(
                                  RegExp(
                                      r'\.(mp3|m4a|wav|flac)$',
                                      caseSensitive: false),
                                  '')
                          : "Müzik Seçilmedi",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 12,
                          color: Colors.white,
                          fontWeight: FontWeight.w500)),
                ),
              ]),
              if (_duration.inMilliseconds > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: SizedBox(
                    width: 120,
                    height: 2,
                    child: LinearProgressIndicator(
                      value: _position.inMilliseconds /
                          _duration.inMilliseconds,
                      backgroundColor: Colors.white12,
                      valueColor: AlwaysStoppedAnimation<Color>(
                          _accentColor),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      iconSize: 40,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 64, minHeight: 46),
                      icon: const Icon(Icons.skip_previous, color: Colors.white),
                      onPressed: () => _trackIndex < 0
                          ? _playTrack(0)
                          : _playTrack(_trackIndex - 1),
                    ),
                    IconButton(
                      iconSize: 48,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 72, minHeight: 46),
                      icon: Icon(
                          _isPlaying
                              ? Icons.pause_circle_filled
                              : Icons.play_circle_filled,
                          color: _accentColor),
                      onPressed: _togglePlayPause,
                    ),
                    IconButton(
                      iconSize: 40,
                      padding: EdgeInsets.zero,
                      constraints:
                          const BoxConstraints(minWidth: 64, minHeight: 46),
                      icon: const Icon(Icons.skip_next, color: Colors.white),
                      onPressed: () => _trackIndex < 0
                          ? _playTrack(0)
                          : _playTrack(_trackIndex + 1),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      GestureDetector(
                        onTap: () {
                          setState(() =>
                              _screensaverAsset = 'assets/tr_flag.png');
                        },
                        child: AnimatedBuilder(
                          animation: _waveAnim,
                          builder: (context, child) {
                            final wave =
                                math.sin(_waveAnim.value * math.pi * 2);
                            return Transform(
                              alignment: Alignment.center,
                              transform: Matrix4.identity()
                                ..setEntry(3, 2, 0.0015)
                                ..rotateZ(wave * 0.06)
                                ..scale(1.0 + wave * 0.05),
                              child: child,
                            );
                          },
                          child: const CircleAvatar(
                            radius: 36,
                            backgroundColor: Colors.black,
                            backgroundImage: AssetImage('assets/tr_flag.png'),
                          ),
                        ),
                      ),
                      IconButton(
                          iconSize: 40,
                          padding: const EdgeInsets.all(8),
                          icon: Icon(Icons.navigation,
                              color: _accentColor),
                          onPressed: () => InstalledApps.startApp(
                              "com.google.android.apps.maps")),
                      IconButton(
                          iconSize: 40,
                          padding: const EdgeInsets.all(8),
                          icon: const Icon(Icons.queue_music,
                              color: Colors.white),
                          onPressed: _showSongsModal),
                      IconButton(
                          iconSize: 40,
                          padding: const EdgeInsets.all(8),
                          icon: Icon(Icons.bluetooth_searching,
                              color: _obdOk ? Colors.greenAccent : Colors.redAccent),
                          onPressed: _showObdBtModal),
                      IconButton(
                          iconSize: 40,
                          padding: const EdgeInsets.all(8),
                          icon: const Icon(Icons.bluetooth_audio,
                              color: Colors.lightBlueAccent),
                          onPressed: _openBtAudio),
                      IconButton(
                          iconSize: 40,
                          padding: const EdgeInsets.all(8),
                          icon: Icon(Icons.build_circle,
                              color: _dtcs.isEmpty
                                  ? Colors.white54
                                  : Colors.redAccent),
                          onPressed: _showDtcModal),
                      IconButton(
                          iconSize: 40,
                          padding: const EdgeInsets.all(8),
                          icon: Icon(Icons.analytics,
                              color: _showObdPanel
                                  ? _accentColor
                                  : Colors.white70),
                          onPressed: () {
                            setState(() => _showObdPanel = !_showObdPanel);
                          }),
                      IconButton(
                          iconSize: 40,
                          padding: const EdgeInsets.all(8),
                          icon: Icon(Icons.directions_car,
                              color: _carColorValue == Colors.transparent
                                  ? Colors.white70
                                  : _carColorValue),
                          onPressed: () =>
                              _showColorWheelDialog(isCarColor: true)),
                      IconButton(
                          iconSize: 40,
                          padding: const EdgeInsets.all(8),
                          icon: Icon(Icons.format_paint,
                              color: _accentColor),
                          onPressed: () =>
                              _showColorWheelDialog(isCarColor: false)),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1F3A3E),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 6),
                          minimumSize: const Size(0, 46),
                        ),
                        onPressed: _showAppsModal,
                        child: const Text("MENÜ",
                            style: TextStyle(
                                fontSize: 18, fontWeight: FontWeight.bold)),
                      ),
                      GestureDetector(
                        onTap: () {
                          setState(() => _screensaverAsset =
                              _teams[_teamIdx]['asset']);
                        },
                        onLongPress: () async {
                          setState(() =>
                              _teamIdx = (_teamIdx + 1) % _teams.length);
                          (await SharedPreferences.getInstance())
                              .setInt('team_idx', _teamIdx);
                        },
                        child: AnimatedBuilder(
                          animation: _waveAnim,
                          builder: (context, child) {
                            final wave = math.sin(
                                _waveAnim.value * math.pi * 2 + 1.5);
                            return Transform(
                              alignment: Alignment.center,
                              transform: Matrix4.identity()
                                ..setEntry(3, 2, 0.0015)
                                ..rotateZ(wave * 0.05)
                                ..scale(1.0 + wave * 0.05),
                              child: child,
                            );
                          },
                          child: CircleAvatar(
                            radius: 36,
                            backgroundColor: Colors.black,
                            backgroundImage:
                                AssetImage(_teams[_teamIdx]['asset']),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        
        if (_showObdPanel)
  Positioned(
    left: 20,
    right: 20,
    top: 70,
    bottom: 90,
    child: GestureDetector(
      onTap: () => setState(() => _showObdPanel = false),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
              color: _accentColor.withValues(alpha: 0.5),
              width: 1.5),
        ),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(Icons.analytics,
                        color: _accentColor, size: 16),
                    const SizedBox(width: 6),
                    Text("OBD Verileri",
                        style: TextStyle(
                            color: _accentColor,
                            fontSize: 14,
                            fontWeight: FontWeight.bold)),
                  ],
                ),
                GestureDetector(
                  onTap: () =>
                      setState(() => _showObdPanel = false),
                  child: const Icon(Icons.close,
                      color: Colors.white70, size: 18),
                ),
              ],
            ),
            const Divider(color: Colors.white24, height: 12),
            Expanded(
              child: SingleChildScrollView(
                child: Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  children: [
                    _obdDataItem("Motor Yükü", "%$_load"),
                    _obdDataItem("Soğutma", "$_temp°C"),
                    _obdDataItem("STFT", "${_stft.toStringAsFixed(1)}%"),
                    _obdDataItem("LTFT", "${_ltft.toStringAsFixed(1)}%"),
                    _obdDataItem("Emme Manifold", "$_manifold kPa"),
                    _obdDataItem("Motor Devri", "$_rpm rpm"),
                    _obdDataItem("Araç Hızı", "$_speed km/h"),
                    _obdDataItem("Ateşleme Avansı", "${_timingAdvance.toStringAsFixed(1)}°"),
                    _obdDataItem("Emme Hava", "$_intakeTemp°C"),
                    _obdDataItem("MAF", "${_maf.toStringAsFixed(1)} g/s"),
                    _obdDataItem("Gaz Kelebeği", "%$_throttle"),
                    _obdDataItem("Yakıt Seviyesi", "%$_fuelLevel"),
                    _obdDataItem("Kontrol Voltajı", _volt),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  ),
        ],
      );
    },
  );
 }
          
void _togglePlayPause() {
  if (_tracks.isEmpty) return;
  if (_isPlaying) {
    _audio.pause();
  } else if (_trackIndex < 0) {
    _playTrack(0);
  } else {
    _audio.play();
  }
}

Widget _cornerStat(IconData icon, String value, Color color) {
  return Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(icon, size: 30, color: _accentColor),
      const SizedBox(width: 6),
      Text(value,
          style: TextStyle(
              fontSize: 24, fontWeight: FontWeight.bold, color: color)),
    ],
  );
}

Widget _obdDataItem(String label, String value) {
  return SizedBox(
    width: 150,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label,
            style: const TextStyle(fontSize: 10, color: Colors.white54)),
        Text(value,
            style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.bold,
                color: _accentColor)),
      ],
    ),
  );
}

Future<void> _connectObdTo(String mac) async {
  final sp = await SharedPreferences.getInstance();
  await sp.setString('obd_mac_address', mac);
  await sp.setBool('obd_no_auto', false);
  for (int i = 0; i < 60 && _connecting; i++) {
    await Future.delayed(const Duration(milliseconds: 250));
  }
  _dropObd();
  await Future.delayed(const Duration(milliseconds: 300));
  await _initObdLink();
}

void _showObdBtModal() {
  bool btOn = false, scanning = false, loaded = false, busy = false;
  String info = "";
  String? savedMac;
  List<BluetoothDevice> bonded = [];
  final Map<String, BluetoothDiscoveryResult> found = {};
  StreamSubscription<BluetoothDiscoveryResult>? scanSub;

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.black,
    constraints:
        BoxConstraints(maxHeight: MediaQuery.of(context).size.height * 0.92),
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setM) {
        void upd() {
          if (ctx.mounted) setM(() {});
        }

        Future<void> refresh() async {
          final sp = await SharedPreferences.getInstance();
          savedMac = sp.getString('obd_mac_address');
          try {
            final st = await FlutterBluetoothSerial.instance.state;
            btOn = st == BluetoothState.STATE_ON;
            bonded = btOn
                ? await FlutterBluetoothSerial.instance.getBondedDevices()
                : [];
          } catch (_) {}
          upd();
        }

        if (!loaded) {
          loaded = true;
          refresh();
        }

        String nameOf(String mac) {
          for (final d in bonded) {
            if (d.address == mac) return d.name ?? mac;
          }
          return mac;
        }

        Future<void> toggleBt(bool on) async {
          busy = true;
          info = on ? "Bluetooth açılıyor..." : "Bluetooth kapatılıyor...";
          upd();
          try {
            if (on) {
              await FlutterBluetoothSerial.instance.requestEnable();
            } else {
              await FlutterBluetoothSerial.instance.requestDisable();
            }
          } catch (_) {}
          await Future.delayed(const Duration(milliseconds: 800));
          busy = false;
          info = "";
          await refresh();
        }

        Future<void> connectTo(String mac) async {
          busy = true;
          info = "Bağlanıyor... (30 sn kadar sürebilir)";
          upd();
          await _connectObdTo(mac);
          savedMac = mac;
          busy = false;
          info = _obdOk
              ? "Bağlandı ✓"
              : "Bağlanamadı. Adaptörün takılı ve kontağın açık olduğunu kontrol et.";
          upd();
        }

        Future<void> forget() async {
          final sp = await SharedPreferences.getInstance();
          await sp.remove('obd_mac_address');
          await sp.setBool('obd_no_auto', true);
          _dropObd();
          savedMac = null;
          info = "Kayıtlı cihaz silindi";
          upd();
        }

        Future<void> scan() async {
          if (scanning || busy) return;
          if (!btOn) {
            info = "Önce Bluetooth'u aç";
            upd();
            return;
          }
          await scanSub?.cancel();
          found.clear();
          scanning = true;
          info = "Aranıyor...";
          upd();
          try {
            scanSub = FlutterBluetoothSerial.instance.startDiscovery().listen(
              (r) {
                found[r.device.address] = r;
                upd();
              },
              onDone: () {
                scanning = false;
                info = found.isEmpty ? "Cihaz bulunamadı" : "";
                upd();
              },
            );
          } catch (_) {
            scanning = false;
            info = "Arama başlatılamadı (izinleri kontrol et)";
            upd();
          }
        }

        Future<void> pairAndConnect(BluetoothDevice d) async {
          if (busy) return;
          await scanSub?.cancel();
          FlutterBluetoothSerial.instance.cancelDiscovery().catchError((_) {});
          scanning = false;
          busy = true;
          info = "Eşleşiyor...";
          upd();
          bool ok = d.isBonded;
          if (!ok) {
            for (final pin in ["1234", "0000"]) {
              FlutterBluetoothSerial.instance
                  .setPairingRequestHandler((request) async {
                if (request.pairingVariant == PairingVariant.Pin) return pin;
                return null;
              });
              try {
                ok = (await FlutterBluetoothSerial.instance
                        .bondDeviceAtAddress(d.address)) ==
                    true;
              } catch (_) {
                ok = false;
              }
              if (ok) break;
            }
            FlutterBluetoothSerial.instance.setPairingRequestHandler(null);
          }
          if (!ok) {
            busy = false;
            info = "Eşleşme başarısız";
            upd();
            return;
          }
          bonded = await FlutterBluetoothSerial.instance.getBondedDevices();
          busy = false;
          await connectTo(d.address);
        }

        final unpaired =
            found.values.where((r) => !r.device.isBonded).toList();

        return ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Icon(Icons.bluetooth_searching, color: _accentColor),
                const SizedBox(width: 8),
                Expanded(
                  child: Text("OBD Bluetooth",
                      style: TextStyle(
                          color: _accentColor,
                          fontSize: 18,
                          fontWeight: FontWeight.bold)),
                ),
                const Text("Bluetooth",
                    style: TextStyle(color: Colors.white70, fontSize: 12)),
                Switch(
                  value: btOn,
                  activeColor: _accentColor,
                  onChanged: busy ? null : (v) => toggleBt(v),
                ),
              ],
            ),
            Text(
              _obdOk ? "OBD durumu: Bağlı" : "OBD durumu: Bağlı değil ($_obdStatus)",
              style: TextStyle(
                  color: _obdOk ? Colors.greenAccent : Colors.redAccent,
                  fontSize: 13,
                  fontWeight: FontWeight.bold),
            ),
            if (info.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(info,
                    style: const TextStyle(
                        color: Colors.amberAccent, fontSize: 12)),
              ),
            const SizedBox(height: 8),
            if (savedMac != null)
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                    color: Colors.white10,
                    borderRadius: BorderRadius.circular(10)),
                child: Row(
                  children: [
                    const Icon(Icons.star, color: Colors.amberAccent, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(nameOf(savedMac!),
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold)),
                          Text(savedMac!,
                              style: const TextStyle(
                                  color: Colors.white54, fontSize: 11)),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: busy ? null : () => connectTo(savedMac!),
                      child: const Text("Bağlan"),
                    ),
                    TextButton(
                      onPressed: busy ? null : forget,
                      child: const Text("Unut",
                          style: TextStyle(color: Colors.redAccent)),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            const Text("Eşleşmiş cihazlar",
                style: TextStyle(color: Colors.white70, fontSize: 13)),
            if (bonded.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: Text("Yok",
                    style: TextStyle(color: Colors.white38, fontSize: 12)),
              ),
            for (final d in bonded)
              ListTile(
                dense: true,
                leading: const Icon(Icons.bluetooth, color: Colors.white70),
                title: Text(d.name ?? "Bilinmeyen",
                    style: const TextStyle(color: Colors.white)),
                subtitle: Text(d.address,
                    style:
                        const TextStyle(color: Colors.white38, fontSize: 11)),
                trailing: d.address == savedMac
                    ? Icon(Icons.check_circle, color: _accentColor)
                    : null,
                onTap: busy ? null : () => connectTo(d.address),
              ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: (scanning || busy) ? null : scan,
              icon: scanning
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.search),
              label: Text(scanning ? "Aranıyor..." : "Yeni cihaz ara"),
            ),
            for (final r in unpaired)
              ListTile(
                dense: true,
                leading: const Icon(Icons.bluetooth_disabled,
                    color: Colors.white54),
                title: Text(
                    (r.device.name == null || r.device.name!.isEmpty)
                        ? "Bilinmeyen"
                        : r.device.name!,
                    style: const TextStyle(color: Colors.white)),
                subtitle: Text("${r.device.address}  •  ${r.rssi} dBm",
                    style:
                        const TextStyle(color: Colors.white38, fontSize: 11)),
                trailing: const Text("Eşleş ve bağlan",
                    style: TextStyle(color: Colors.lightBlueAccent, fontSize: 12)),
                onTap: busy ? null : () => pairAndConnect(r.device),
              ),
            const SizedBox(height: 8),
            const Text(
              "İpucu: Adaptörü tak, kontağı aç, 'Yeni cihaz ara'ya bas. Şifre sorulursa 1234 ve 0000 otomatik denenir.",
              style: TextStyle(color: Colors.white38, fontSize: 11),
            ),
          ],
        );
      },
    ),
  ).whenComplete(() {
    scanSub?.cancel();
    FlutterBluetoothSerial.instance.cancelDiscovery().catchError((_) {});
  });
}

void _showSongsModal() {
  showModalBottomSheet(
    context: context,
    backgroundColor: Colors.black,
    builder: (_) => ListView.builder(
      itemCount: _tracks.length,
      itemBuilder: (_, idx) => ListTile(
        title: Text(_tracks[idx].path.split('/').last,
            style: TextStyle(
                color: idx == _trackIndex
                    ? _accentColor
                    : Colors.white)),
        trailing: idx == _trackIndex
            ? Icon(Icons.volume_up, color: _accentColor)
            : null,
        onTap: () {
          _playTrack(idx);
          Navigator.pop(context);
        },
      ),
    ),
  );
}

void _showDtcModal() {
  showModalBottomSheet(
    context: context,
    backgroundColor: Colors.black,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setModalState) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
            Text("Arıza Kodları (DTC)",
                style: TextStyle(
                    color: _accentColor,
                    fontSize: 18,
                    fontWeight: FontWeight.bold)),
            Row(children: [
              TextButton(
                onPressed: () async {
                  await _readDtcs();
                  setModalState(() {});
                  if (mounted) setState(() {});
                },
                child: const Text("Oku"),
              ),
              TextButton(
                onPressed: () async {
                  final r = await _writeObd("04", timeoutMs: 3000);
                  if (r.contains("44") && mounted) {
                    setState(() => _dtcs = []);
                  }
                  setModalState(() {});
                },
                child: const Text("Temizle",
                    style: TextStyle(color: Colors.redAccent)),
              ),
            ]),
          ]),
          const Divider(color: Colors.white24),
          _dtcs.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text("Arıza kodu yok",
                      style: TextStyle(color: Colors.white54)),
                )
              : Column(
                  children: _dtcs
                      .map((d) => ListTile(
                            dense: true,
                            leading: const Icon(Icons.error_outline,
                                color: Colors.redAccent),
                            title: Text(d,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold)),
                          ))
                      .toList(),
                ),
        ]),
      ),
    ),
  );
}

void _showAppsModal() {
  showModalBottomSheet(
    context: context,
    backgroundColor: Colors.black,
    builder: (ctx) => FutureBuilder(
      future: InstalledApps.getInstalledApps(true, false),
      builder: (_, snap) => !snap.hasData
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              children: snap.data!
                  .map((app) => ListTile(
                        title: Text(app.name),
                        onTap: () {
                          InstalledApps.startApp(app.packageName);
                          Navigator.pop(ctx);
                        },
                      ))
                  .toList(),
            ),
    ),
  );
}
  bool _onHardwareKey(KeyEvent event) {
    if (event is! KeyDownEvent) return false;
    final key = event.logicalKey;

    void showKey() {
      _lastKeyTimer?.cancel();
      if (mounted) {
        setState(() => _lastKey =
            "Tuş: ${key.keyLabel.isEmpty ? key.debugName : key.keyLabel} "
            "(0x${key.keyId.toRadixString(16)})");
      }
      _lastKeyTimer = Timer(const Duration(seconds: 5), () {
        if (mounted) setState(() => _lastKey = null);
      });
    }

    if (key == LogicalKeyboardKey.mediaPlayPause) {
      if (_isPlaying) {
        _audio.pause();
      } else {
        _trackIndex < 0 ? _playTrack(0) : _audio.play();
      }
      return true;
    }
    if (key == LogicalKeyboardKey.mediaPlay) {
      _trackIndex < 0 ? _playTrack(0) : _audio.play();
      return true;
    }
    if (key == LogicalKeyboardKey.mediaPause) {
      _audio.pause();
      return true;
    }
    if (key == LogicalKeyboardKey.mediaStop) {
      _audio.stop();
      return true;
    }
    if (key == LogicalKeyboardKey.mediaTrackNext ||
        key == LogicalKeyboardKey.mediaFastForward) {
      _playTrack(_trackIndex + 1);
      return true;
    }
    if (key == LogicalKeyboardKey.mediaTrackPrevious ||
        key == LogicalKeyboardKey.mediaRewind) {
      _playTrack(_trackIndex - 1);
      return true;
    }
    // Tanınmayan tuş: ekranda kodunu göster (teşhis)
    showKey();
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && _screensaverAsset != null) {
          setState(() => _screensaverAsset = null);
        }
      },
      child: Focus(
      autofocus: true,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: _screensaverAsset != null
              ? _screensaverView()
              : Stack(
                  children: [
                    _bmwGaugePanel(),
                    if (_lastKey != null)
                      Positioned(
                        top: 4,
                        left: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                              color: Colors.black87,
                              borderRadius: BorderRadius.circular(6)),
                          child: Text(_lastKey!,
                              style: const TextStyle(
                                  fontSize: 11, color: Colors.amberAccent)),
                        ),
                      ),
                    if (_dtcs.isNotEmpty || (_fuelLevel > 0 && _fuelLevel < 15))
                      Positioned(
                        top: 8,
                        right: 20,
                        child: Row(
                          children: [
                            if (_dtcs.isNotEmpty)
                              const Tooltip(
                                message: "Motor arızası",
                                child: Icon(Icons.warning_amber_rounded,
                                    color: Colors.redAccent, size: 16),
                              ),
                            if (_dtcs.isNotEmpty &&
                                _fuelLevel > 0 &&
                                _fuelLevel < 15)
                              const SizedBox(width: 4),
                            if (_fuelLevel > 0 && _fuelLevel < 15)
                              Tooltip(
                                message: "Düşük yakıt",
                                child: Icon(Icons.local_gas_station,
                                    color: Colors.orangeAccent, size: 16),
                              ),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
      ),
    ));
  }
}

class _CapsulePainter extends CustomPainter {
  final double speedRatio;
  final double rpmRatio;
  final Color accentColor;
  final Color lineColor;

  _CapsulePainter({
    required this.speedRatio,
    required this.rpmRatio,
    required this.accentColor,
    required this.lineColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final circuitPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.12)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final dotPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.25)
      ..style = PaintingStyle.fill;

    for (double y = size.height * 0.08; y < size.height * 0.92; y += size.height * 0.11) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), circuitPaint);
    }
    for (double x = size.width * 0.05; x < size.width; x += size.width * 0.09) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height * 0.92), circuitPaint);
    }

    // SOL HİLAL (HIZ)
    final leftCenter = Offset(size.width * 0.16, size.height * 0.44);
    final leftRadius = size.height * 0.38;
    final leftRect = Rect.fromCircle(center: leftCenter, radius: leftRadius);

    final leftArcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..color = Colors.white70
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(leftRect, math.pi * 0.5, math.pi * 1.2, false, leftArcPaint);

    final leftGlowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 16
      ..color = accentColor.withValues(alpha: 0.2)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16);
    canvas.drawArc(leftRect, math.pi * 0.5, math.pi * 1.2, false, leftGlowPaint);

    final leftInnerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = accentColor.withValues(alpha: 0.5);
    canvas.drawArc(leftRect.deflate(10), math.pi * 0.5, math.pi * 1.2, false,
        leftInnerPaint);

    final tickPaint = Paint()
      ..color = accentColor.withValues(alpha: 0.5)
      ..strokeWidth = 2;
    for (int i = 0; i <= 8; i++) {
      final angle = math.pi * 0.5 + math.pi * 1.2 * (i / 8);
      final inner = Offset(
        leftCenter.dx + (leftRadius - 4) * math.cos(angle),
        leftCenter.dy + (leftRadius - 4) * math.sin(angle),
      );
      final outer = Offset(
        leftCenter.dx + (leftRadius + 8) * math.cos(angle),
        leftCenter.dy + (leftRadius + 8) * math.sin(angle),
      );
      canvas.drawLine(inner, outer, tickPaint);
    }

    if (speedRatio > 0.01) {
      final speedColor = Color.lerp(accentColor, Colors.white, speedRatio * 0.3)!;
      final fillPaint = Paint()
        ..color = speedColor.withValues(alpha: 0.15 + 0.35 * speedRatio)
        ..style = PaintingStyle.fill;
      canvas.drawArc(
          leftRect.deflate(4),
          math.pi * 0.5,
          math.pi * 1.2 * speedRatio,
          true,
          fillPaint);

      final activeArcPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6 + 4 * speedRatio
        ..color = speedColor.withValues(alpha: 0.7 + 0.3 * speedRatio)
        ..strokeCap = StrokeCap.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2 + 4 * speedRatio);
      canvas.drawArc(
          leftRect, math.pi * 0.5, math.pi * 1.2 * speedRatio, false, activeArcPaint);
    }

    // SAĞ HİLAL (RPM)
    final rightCenter = Offset(size.width * 0.84, size.height * 0.44);
    final rightRadius = size.height * 0.38;
    final rightRect = Rect.fromCircle(center: rightCenter, radius: rightRadius);

    final rightArcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..color = Colors.white70
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rightRect, math.pi * 0.5, -math.pi * 1.2, false, rightArcPaint);

    final rightGlowPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 16
      ..color = accentColor.withValues(alpha: 0.2)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16);
    canvas.drawArc(rightRect, math.pi * 0.5, -math.pi * 1.2, false, rightGlowPaint);

    final rightInnerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = accentColor.withValues(alpha: 0.5);
    canvas.drawArc(rightRect.deflate(10), math.pi * 0.5, -math.pi * 1.2, false,
        rightInnerPaint);

    for (int i = 0; i <= 8; i++) {
      final angle = math.pi * 0.5 - math.pi * 1.2 * (i / 8);
      final inner = Offset(
        rightCenter.dx + (rightRadius - 4) * math.cos(angle),
        rightCenter.dy + (rightRadius - 4) * math.sin(angle),
      );
      final outer = Offset(
        rightCenter.dx + (rightRadius + 8) * math.cos(angle),
        rightCenter.dy + (rightRadius + 8) * math.sin(angle),
      );
      canvas.drawLine(inner, outer, tickPaint);
    }
    if (rpmRatio > 0.01) {
      final rpmColor = rpmRatio < 0.85
          ? accentColor
          : Color.lerp(Colors.redAccent, Colors.red, (rpmRatio - 0.85) / 0.15)!;
      final fillPaint = Paint()
        ..color = rpmColor.withValues(alpha: 0.15 + 0.35 * rpmRatio)
        ..style = PaintingStyle.fill;
      canvas.drawArc(
          rightRect.deflate(4),
          math.pi * 0.5,
          -math.pi * 1.2 * rpmRatio,
          true,
          fillPaint);

      final activeArcPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6 + 4 * rpmRatio
        ..color = rpmColor.withValues(alpha: 0.7 + 0.3 * rpmRatio)
        ..strokeCap = StrokeCap.round
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2 + 4 * rpmRatio);
      canvas.drawArc(
          rightRect, math.pi * 0.5, -math.pi * 1.2 * rpmRatio, false, activeArcPaint);
    }

    final corners = [
      Offset(size.width * 0.04, size.height * 0.15),
      Offset(size.width * 0.04, size.height * 0.78),
      Offset(size.width * 0.96, size.height * 0.15),
      Offset(size.width * 0.96, size.height * 0.78),
    ];
    for (final c in corners) {
      canvas.drawCircle(c, 2.5, dotPaint);
      canvas.drawCircle(
        c,
        7,
        Paint()
          ..color = accentColor.withValues(alpha: 0.2)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CapsulePainter old) =>
      old.speedRatio != speedRatio ||
      old.rpmRatio != rpmRatio ||
      old.accentColor != accentColor;
}
          
class _ColorWheelPainter extends CustomPainter {
  final double hue;
  final double sat;

  _ColorWheelPainter({required this.hue, required this.sat});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2;
    final rect = Rect.fromCircle(center: center, radius: radius);

    final hueColors = List.generate(
        13, (i) => HSVColor.fromAHSV(1.0, (i * 30.0) % 360, 1.0, 1.0).toColor());
    canvas.drawCircle(
        center,
        radius,
        Paint()..shader = SweepGradient(colors: hueColors).createShader(rect));
    canvas.drawCircle(
        center,
        radius,
        Paint()
          ..shader = const RadialGradient(
            colors: [Colors.white, Color(0x00FFFFFF)],
          ).createShader(rect));

    final a = hue * math.pi / 180;
    final pos = Offset(
      center.dx + radius * sat * math.cos(a),
      center.dy + radius * sat * math.sin(a),
    );
    canvas.drawCircle(
        pos,
        8,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5);
    canvas.drawCircle(
        pos,
        8,
        Paint()
          ..color = Colors.black
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1);
  }

  @override
  bool shouldRepaint(covariant _ColorWheelPainter old) =>
      old.hue != hue || old.sat != sat;
}

         
