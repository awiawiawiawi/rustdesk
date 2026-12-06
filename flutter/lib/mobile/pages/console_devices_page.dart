// RL: native device list for the technician (like the desktop RL-Control).
// Logs in to the RL console, shows the live device list, tap-to-connect.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../common.dart';
import '../../models/platform_model.dart';
import 'home_page.dart';

const _kUserKey = 'rl-console-user';
const _kPassKey = 'rl-console-pass';

// RL dark palette (matches the Windows apps + the approved mockup).
const _bg = Color(0xFF060A14);
const _card = Color(0xFF151D33);
const _card2 = Color(0xFF1C2740);
const _line = Color(0xFF273349);
const _txt = Color(0xFFE8EDF7);
const _muted = Color(0xFF8C9BB5);
const _blue = Color(0xFF60A5FA);
const _acc1 = Color(0xFF3B82F6);
const _acc2 = Color(0xFF2563EB);
const _green = Color(0xFF10B981);
const _red = Color(0xFFF43F5E);
const _violet = Color(0xFF6366F1);

// Console endpoints: internal (fast, on-LAN) preferred, external HTTPS fallback.
// The relay used for a connection matches whichever console responded.
class _Endpoint {
  final String base;
  final String relay;
  const _Endpoint(this.base, this.relay);
}

const List<_Endpoint> _endpoints = [
  _Endpoint('http://192.168.72.170:21120', '192.168.72.170'),
  _Endpoint('https://62.0.85.70', '62.0.85.70'),
];

class ConsoleDevicesPage extends StatefulWidget implements PageShape {
  ConsoleDevicesPage({Key? key}) : super(key: key);

  @override
  final String title = 'מכשירים';

  @override
  final Widget icon = const Icon(Icons.devices);

  @override
  final List<Widget> appBarActions = [];

  @override
  State<ConsoleDevicesPage> createState() => _ConsoleDevicesPageState();
}

class _ConsoleDevicesPageState extends State<ConsoleDevicesPage> {
  final _userCtrl = TextEditingController();
  final _passCtrl = TextEditingController();
  final _searchCtrl = TextEditingController();

  late final IOClient _client;
  String? _cookie;
  _Endpoint? _ep; // which console we reached
  bool _loggedIn = false;
  bool _busy = false;
  String? _error;
  List<dynamic> _devices = [];
  String _search = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    final io = HttpClient()
      ..badCertificateCallback = ((X509Certificate cert, String host, int port) => true)
      ..connectionTimeout = const Duration(seconds: 6);
    _client = IOClient(io);
    _userCtrl.text = bind.mainGetLocalOption(key: _kUserKey);
    _passCtrl.text = bind.mainGetLocalOption(key: _kPassKey);
    if (_userCtrl.text.isNotEmpty && _passCtrl.text.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _login(save: false));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _userCtrl.dispose();
    _passCtrl.dispose();
    _searchCtrl.dispose();
    try {
      _client.close();
    } catch (_) {}
    super.dispose();
  }

  // Try each endpoint: POST /login (no redirect) -> read rl cookie -> GET /api/devices.
  Future<void> _login({bool save = true}) async {
    final user = _userCtrl.text.trim();
    final pass = _passCtrl.text;
    if (user.isEmpty || pass.isEmpty) {
      setState(() => _error = 'נא להזין שם משתמש וסיסמה');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    String? lastErr;
    for (final ep in _endpoints) {
      try {
        final req = http.Request('POST', Uri.parse('${ep.base}/login'))
          ..followRedirects = false
          ..headers['Content-Type'] = 'application/x-www-form-urlencoded'
          ..body =
              'username=${Uri.encodeQueryComponent(user)}&password=${Uri.encodeQueryComponent(pass)}';
        final resp =
            await _client.send(req).timeout(const Duration(seconds: 8));
        await resp.stream.drain();
        final sc = resp.headers['set-cookie'] ?? '';
        final m = RegExp(r'rl=([^;]+)').firstMatch(sc);
        final token = m?.group(1);
        if (token == null || token.isEmpty) {
          lastErr = 'שם משתמש או סיסמה שגויים';
          continue;
        }
        // validate by fetching devices
        final cookie = 'rl=$token';
        final dr = await _client.get(Uri.parse('${ep.base}/api/devices'),
            headers: {'Cookie': cookie}).timeout(const Duration(seconds: 10));
        if (dr.statusCode != 200) {
          lastErr = 'שגיאת התחברות (${dr.statusCode})';
          continue;
        }
        final data = jsonDecode(utf8.decode(dr.bodyBytes));
        if (data is! List) {
          lastErr = 'תשובה לא תקינה מהשרת';
          continue;
        }
        if (save) {
          await bind.mainSetLocalOption(key: _kUserKey, value: user);
          await bind.mainSetLocalOption(key: _kPassKey, value: pass);
        }
        if (!mounted) return;
        setState(() {
          _ep = ep;
          _cookie = cookie;
          _loggedIn = true;
          _devices = data;
          _busy = false;
          _error = null;
        });
        _startAutoRefresh();
        return;
      } catch (e) {
        lastErr = 'לא ניתן להגיע לשרת';
        continue;
      }
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = lastErr ?? 'ההתחברות נכשלה';
    });
  }

  void _startAutoRefresh() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 8), (_) => _refresh());
  }

  Future<void> _refresh() async {
    final ep = _ep;
    final cookie = _cookie;
    if (ep == null || cookie == null) return;
    try {
      final dr = await _client.get(Uri.parse('${ep.base}/api/devices'),
          headers: {'Cookie': cookie}).timeout(const Duration(seconds: 10));
      if (dr.statusCode == 401) {
        // session expired
        if (mounted) setState(() => _loggedIn = false);
        _timer?.cancel();
        return;
      }
      if (dr.statusCode == 200) {
        final data = jsonDecode(utf8.decode(dr.bodyBytes));
        if (data is List && mounted) setState(() => _devices = data);
      }
    } catch (_) {}
  }

  void _logout() {
    _timer?.cancel();
    setState(() {
      _loggedIn = false;
      _cookie = null;
      _devices = [];
      _error = null;
    });
  }

  void _connectTo(Map d) {
    final id = (d['id'] ?? '').toString();
    if (id.isEmpty) return;
    final pw = (d['pw'] ?? '').toString();
    // Pick a relay BOTH sides can reach, based on where the customer device is:
    //  - customer on our LAN (ping.internal) -> internal relay (direct, no NAT hairpin)
    //  - customer off-LAN                    -> external relay (already-open relay port)
    // The technician is always inside our network (console reached internally).
    final ping = d['ping'] is Map ? d['ping'] as Map : null;
    final custInternal = ping != null && ping['internal'] == true;
    final relay = custInternal ? '192.168.72.170' : '62.0.85.70';
    final target = '$id/r@$relay';
    connect(context, target, password: pw.isNotEmpty ? pw : 'RL123456');
  }

  List<Map> get _visible {
    final q = _search.trim().toLowerCase();
    final list = _devices.whereType<Map>().where((d) {
      final online = d['online'] == true;
      final active = (d['active_by'] is List) && (d['active_by'] as List).isNotEmpty;
      if (!online && !active) return false;
      if (q.isEmpty) return true;
      final hay = '${d['name'] ?? ''} ${d['id'] ?? ''} ${d['ip'] ?? ''}'.toLowerCase();
      return hay.contains(q);
    }).toList();
    list.sort((a, b) {
      final aa = (a['active_by'] is List) && (a['active_by'] as List).isNotEmpty;
      final ba = (b['active_by'] is List) && (b['active_by'] as List).isNotEmpty;
      if (aa != ba) return aa ? -1 : 1;
      return '${a['name'] ?? a['id']}'.compareTo('${b['name'] ?? b['id']}');
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        color: _bg,
        child: _loggedIn ? _buildList(context) : _buildLogin(context),
      ),
    );
  }

  // RL gradient "RL" logo box.
  Widget _logo(double size) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [_acc1, _violet],
        ),
        borderRadius: BorderRadius.circular(size * 0.28),
        boxShadow: [
          BoxShadow(
              color: _acc1.withOpacity(0.4),
              blurRadius: 18,
              offset: const Offset(0, 6)),
        ],
      ),
      child: Center(
        child: Text('RL',
            style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w800,
                fontSize: size * 0.4)),
      ),
    );
  }

  Widget _buildLogin(BuildContext context) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: _line),
    );
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _logo(64),
            const SizedBox(height: 16),
            const Text('התחברות לקונסול RL',
                style: TextStyle(
                    fontSize: 20, fontWeight: FontWeight.w800, color: _txt)),
            const SizedBox(height: 4),
            const Text('גישה מרחוק למכשירים',
                style: TextStyle(fontSize: 13, color: _muted)),
            const SizedBox(height: 24),
            TextField(
              controller: _userCtrl,
              textDirection: TextDirection.ltr,
              style: const TextStyle(color: _txt),
              decoration: InputDecoration(
                labelText: 'שם משתמש',
                labelStyle: const TextStyle(color: _muted),
                filled: true,
                fillColor: _card2,
                border: border,
                enabledBorder: border,
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: _acc1),
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _passCtrl,
              obscureText: true,
              textDirection: TextDirection.ltr,
              style: const TextStyle(color: _txt),
              onSubmitted: (_) => _login(),
              decoration: InputDecoration(
                labelText: 'סיסמה',
                labelStyle: const TextStyle(color: _muted),
                filled: true,
                fillColor: _card2,
                border: border,
                enabledBorder: border,
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: const BorderSide(color: _acc1),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: _red)),
            ],
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [_acc1, _acc2]),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: ElevatedButton(
                  onPressed: _busy ? null : () => _login(),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.transparent,
                    shadowColor: Colors.transparent,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: _busy
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(
                                strokeWidth: 2, color: Colors.white))
                        : const Text('התחבר',
                            style: TextStyle(
                                fontWeight: FontWeight.w800, fontSize: 15)),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildList(BuildContext context) {
    final items = _visible;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: _line),
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 12, 13, 4),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  style: const TextStyle(color: _txt, fontSize: 14),
                  onChanged: (v) => setState(() => _search = v),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'חיפוש (שם / מזהה / IP)',
                    hintStyle: const TextStyle(color: _muted, fontSize: 13),
                    prefixIcon: const Icon(Icons.search, size: 20, color: _muted),
                    filled: true,
                    fillColor: _card2,
                    border: border,
                    enabledBorder: border,
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: _acc1),
                    ),
                    contentPadding:
                        const EdgeInsets.symmetric(vertical: 11, horizontal: 8),
                  ),
                ),
              ),
              IconButton(
                  tooltip: 'רענן',
                  onPressed: _refresh,
                  icon: const Icon(Icons.refresh, color: _muted)),
              IconButton(
                  tooltip: 'התנתק',
                  onPressed: _logout,
                  icon: const Icon(Icons.logout, color: _muted)),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
          child: Row(
            children: [
              Text('${items.length} מכשירים',
                  style: const TextStyle(
                      color: _muted, fontSize: 12, fontWeight: FontWeight.w700)),
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? const Center(
                  child: Text('אין מכשירים מחוברים כרגע',
                      style: TextStyle(color: _muted)))
              : RefreshIndicator(
                  onRefresh: _refresh,
                  child: ListView.builder(
                    padding: const EdgeInsets.fromLTRB(13, 0, 13, 12),
                    itemCount: items.length,
                    itemBuilder: (context, i) => _deviceCard(items[i]),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _statusBadge(String label, bool ok) {
    final c = ok ? _green : _red;
    return Container(
      margin: const EdgeInsets.only(left: 6, top: 2),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
      decoration: BoxDecoration(
        color: c.withOpacity(0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: c.withOpacity(0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
          const SizedBox(width: 5),
          Text(label,
              style: TextStyle(
                  color: c, fontSize: 11, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _deviceCard(Map d) {
    final name = (d['name'] ?? '').toString();
    final id = (d['id'] ?? '').toString();
    final ip = (d['ip'] ?? '').toString();
    final active = (d['active_by'] is List) && (d['active_by'] as List).isNotEmpty;
    final activeBy = active ? (d['active_by'] as List).join(', ') : '';
    final online = d['online'] == true;
    final isAgent = (d['kind'] ?? '') == 'agent';
    final ping = d['ping'] is Map ? d['ping'] as Map : null;
    final hasPing = ping != null && ping['updated'] != null && ping['updated'] != 0;

    final liveColor = active ? Colors.orange : (online ? _green : _muted);
    final idFmt = id.length == 9
        ? '${id.substring(0, 3)} ${id.substring(3, 6)} ${id.substring(6)}'
        : id;

    return Container(
      margin: const EdgeInsets.only(bottom: 11),
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Stack(
                alignment: Alignment.bottomRight,
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [Color(0xFF223049), Color(0xFF18233B)],
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(isAgent ? Icons.dns : Icons.computer,
                        color: Colors.white70, size: 21),
                  ),
                  Container(
                    width: 13,
                    height: 13,
                    decoration: BoxDecoration(
                      color: liveColor,
                      shape: BoxShape.circle,
                      border: Border.all(color: _card, width: 2),
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name.isNotEmpty ? name : id,
                        style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: _txt)),
                    const SizedBox(height: 1),
                    Text(idFmt,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(
                            fontSize: 13,
                            color: _blue,
                            letterSpacing: 0.5,
                            fontFamily: 'monospace')),
                    if (ip.isNotEmpty)
                      Text(ip,
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(fontSize: 11, color: _muted)),
                    if (active)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text('בשליטה: $activeBy',
                            style: const TextStyle(
                                fontSize: 11, color: Colors.orange)),
                      ),
                  ],
                ),
              ),
            ],
          ),
          if (hasPing)
            Padding(
              padding: const EdgeInsets.only(top: 11),
              child: Wrap(
                children: [
                  _statusBadge('פנימי', ping['internal'] == true),
                  _statusBadge('נטפרי', ping['netfree'] == true),
                  _statusBadge('אינטרנט', ping['external'] == true),
                ],
              ),
            ),
          const SizedBox(height: 12),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [_acc1, _acc2]),
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                    color: _acc2.withOpacity(0.38),
                    blurRadius: 16,
                    offset: const Offset(0, 7)),
              ],
            ),
            child: ElevatedButton.icon(
              onPressed: () => _connectTo(d),
              icon: const Icon(Icons.desktop_windows, size: 17),
              label: const Text('התחבר',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.transparent,
                shadowColor: Colors.transparent,
                foregroundColor: Colors.white,
                minimumSize: const Size.fromHeight(44),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
