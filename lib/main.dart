import 'dart:convert';
import 'dart:io';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart' hide Event;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:device_calendar/device_calendar.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!kIsWeb && (Platform.isLinux || Platform.isWindows)) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
  await Store.instance.init();
  runApp(const PokedexApp());
}

class Pokemon {
  final int id;
  final String name;
  final String sprite;
  final List<String> types;
  final List<String> abilities;
  final int height;
  final int weight;
  final bool offline;
  const Pokemon({
    required this.id,
    required this.name,
    required this.sprite,
    this.types = const [],
    this.abilities = const [],
    this.height = 0,
    this.weight = 0,
    this.offline = false,
  });
  factory Pokemon.fromJson(Map<String, dynamic> j) => Pokemon(
    id: j['id'] as int,
    name: j['name'] as String,
    sprite:
        (j['sprites']?['other']?['official-artwork']?['front_default'] ??
                j['sprites']?['front_default'] ??
                '')
            as String,
    types: ((j['types'] as List?) ?? [])
        .map((e) => e['type']['name'] as String)
        .toList(),
    abilities: ((j['abilities'] as List?) ?? [])
        .map((e) => e['ability']['name'] as String)
        .toList(),
    height: (j['height'] as int?) ?? 0,
    weight: (j['weight'] as int?) ?? 0,
  );
  factory Pokemon.list(Map<String, dynamic> j) => Pokemon(
    id: int.parse(
      (j['url'] as String).split('/').where((e) => e.isNotEmpty).last,
    ),
    name: j['name'] as String,
    sprite:
        'https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/other/official-artwork/${(j['url'] as String).split('/').where((e) => e.isNotEmpty).last}.png',
  );
}

class DiaryEntry {
  final int? id, pokemonId;
  final String pokemonName, title, description, createdAt;
  final String? photo;
  final double? lat, lon;
  const DiaryEntry({
    this.id,
    this.pokemonId,
    required this.pokemonName,
    required this.title,
    required this.description,
    required this.createdAt,
    this.photo,
    this.lat,
    this.lon,
  });
  factory DiaryEntry.fromMap(Map<String, Object?> m) => DiaryEntry(
    id: m['id'] as int,
    pokemonId: m['pokemon_id'] as int?,
    pokemonName: m['pokemon_name'] as String,
    title: m['title'] as String,
    description: m['description'] as String,
    createdAt: m['created_at'] as String,
    photo: m['photo'] as String?,
    lat: m['lat'] as double?,
    lon: m['lon'] as double?,
  );
}

class Store {
  Store._();
  static final instance = Store._();
  final secure = const FlutterSecureStorage();
  Database? db;
  SharedPreferences? prefs;
  bool get browser => kIsWeb;
  Future<void> init() async {
    prefs = await SharedPreferences.getInstance();
    if (browser) return;
    final root = await getApplicationDocumentsDirectory();
    db = await openDatabase(
      p.join(root.path, 'pokedex_diario.db'),
      version: 1,
      onCreate: (d, _) async {
        await d.execute(
          'CREATE TABLE favoritos (pokemon_id INTEGER PRIMARY KEY, name TEXT NOT NULL)',
        );
        await d.execute(
          'CREATE TABLE registros_diario (id INTEGER PRIMARY KEY AUTOINCREMENT, pokemon_id INTEGER, pokemon_name TEXT NOT NULL, title TEXT NOT NULL, description TEXT NOT NULL, created_at TEXT NOT NULL, photo TEXT, lat REAL, lon REAL)',
        );
        await d.execute(
          'CREATE TABLE pokemon_cache (pokemon_id INTEGER PRIMARY KEY, payload TEXT NOT NULL, cached_at TEXT NOT NULL)',
        );
      },
    );
  }

  Future<Set<int>> favorites() async => browser
      ? (prefs!.getStringList('favorites') ?? []).map(int.parse).toSet()
      : (await db!.query('favoritos'))
            .map((e) => e['pokemon_id'] as int)
            .toSet();
  Future<void> toggle(Pokemon pkm) async {
    final fs = await favorites();
    if (fs.contains(pkm.id)) {
      if (browser) {
        fs.remove(pkm.id);
        await prefs!.setStringList('favorites', fs.map((e) => '$e').toList());
      } else {
        await db!.delete(
          'favoritos',
          where: 'pokemon_id=?',
          whereArgs: [pkm.id],
        );
      }
    } else if (browser) {
      fs.add(pkm.id);
      await prefs!.setStringList('favorites', fs.map((e) => '$e').toList());
    } else {
      await db!.insert('favoritos', {
        'pokemon_id': pkm.id,
        'name': pkm.name,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  Future<void> cache(Pokemon p) async {
    if (!browser)
      await db!.insert('pokemon_cache', {
        'pokemon_id': p.id,
        'payload': jsonEncode({
          'id': p.id,
          'name': p.name,
          'sprites': {'front_default': p.sprite},
          'types': p.types
              .map(
                (t) => {
                  'type': {'name': t},
                },
              )
              .toList(),
          'abilities': p.abilities
              .map(
                (a) => {
                  'ability': {'name': a},
                },
              )
              .toList(),
          'height': p.height,
          'weight': p.weight,
        }),
        'cached_at': DateTime.now().toIso8601String(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<Pokemon?> cached(String query) async {
    if (browser || db == null) return null;
    final id = int.tryParse(query);
    final rows = await db!.query(
      'pokemon_cache',
      where: id == null ? null : 'pokemon_id=?',
      whereArgs: id == null ? null : [id],
    );
    for (final row in rows) {
      final decoded =
          jsonDecode(row['payload'] as String) as Map<String, dynamic>;
      if (id != null || decoded['name'] == query.toLowerCase().trim()) {
        final pokemon = Pokemon.fromJson(decoded);
        return Pokemon(
          id: pokemon.id,
          name: pokemon.name,
          sprite: pokemon.sprite,
          types: pokemon.types,
          abilities: pokemon.abilities,
          height: pokemon.height,
          weight: pokemon.weight,
          offline: true,
        );
      }
    }
    return null;
  }

  Future<List<Pokemon>> cachedPage(int offset) async {
    if (browser || db == null) return [];
    final rows = await db!.query(
      'pokemon_cache',
      orderBy: 'pokemon_id',
      limit: 20,
      offset: offset,
    );
    return rows.map((row) {
      final p = Pokemon.fromJson(
        jsonDecode(row['payload'] as String) as Map<String, dynamic>,
      );
      return Pokemon(
        id: p.id,
        name: p.name,
        sprite: p.sprite,
        types: p.types,
        abilities: p.abilities,
        height: p.height,
        weight: p.weight,
        offline: true,
      );
    }).toList();
  }

  Future<List<DiaryEntry>> entries() async => browser
      ? []
      : (await db!.query(
          'registros_diario',
          orderBy: 'created_at DESC',
        )).map(DiaryEntry.fromMap).toList();
  Future<void> save(DiaryEntry e) async {
    final values = {
      'pokemon_id': e.pokemonId,
      'pokemon_name': e.pokemonName,
      'title': e.title,
      'description': e.description,
      'created_at': e.createdAt,
      'photo': e.photo,
      'lat': e.lat,
      'lon': e.lon,
    };
    if (e.id == null)
      await db!.insert('registros_diario', values);
    else
      await db!.update(
        'registros_diario',
        values,
        where: 'id=?',
        whereArgs: [e.id],
      );
  }

  Future<void> delete(int id) async =>
      db!.delete('registros_diario', where: 'id=?', whereArgs: [id]);
}

class PokedexApp extends StatefulWidget {
  const PokedexApp({super.key});
  @override
  State<PokedexApp> createState() => _PokedexAppState();
}

class _PokedexAppState extends State<PokedexApp> {
  bool dark = false;
  @override
  void initState() {
    super.initState();
    dark = Store.instance.prefs!.getBool('dark') ?? false;
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Pokédex',
    debugShowCheckedModeBanner: false,
    themeMode: dark ? ThemeMode.dark : ThemeMode.light,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xffe53c44)),
      useMaterial3: true,
      scaffoldBackgroundColor: const Color(0xfff5f6f8),
    ),
    darkTheme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xffe53c44),
        brightness: Brightness.dark,
      ),
      useMaterial3: true,
    ),
    home: Catalog(
      onTheme: () async {
        setState(() => dark = !dark);
        await Store.instance.prefs!.setBool('dark', dark);
      },
    ),
  );
}

class Api {
  static Future<List<Pokemon>> page(int offset) async {
    try {
      final r = await http
          .get(
            Uri.parse(
              'https://pokeapi.co/api/v2/pokemon?offset=$offset&limit=20',
            ),
          )
          .timeout(const Duration(seconds: 12));
      if (r.statusCode != 200)
        throw Exception('Não foi possível carregar o catálogo.');
      final result = ((jsonDecode(r.body)['results'] as List).map(
        (e) => Pokemon.list(e as Map<String, dynamic>),
      )).toList();
      for (final pokemon in result) {
        await Store.instance.cache(pokemon);
      }
      return result;
    } catch (_) {
      final cached = await Store.instance.cachedPage(offset);
      if (cached.isNotEmpty) return cached;
      rethrow;
    }
  }

  static Future<Pokemon> detail(String query) async {
    try {
      final r = await http
          .get(
            Uri.parse(
              'https://pokeapi.co/api/v2/pokemon/${Uri.encodeComponent(query.toLowerCase().trim())}',
            ),
          )
          .timeout(const Duration(seconds: 12));
      if (r.statusCode == 404)
        throw Exception('Pokémon não encontrado. Confira o nome ou número.');
      if (r.statusCode != 200) throw Exception('Falha ao consultar a PokéAPI.');
      final pokemon = Pokemon.fromJson(
        jsonDecode(r.body) as Map<String, dynamic>,
      );
      await Store.instance.cache(pokemon);
      return pokemon;
    } catch (e) {
      final cached = await Store.instance.cached(query);
      if (cached != null) return cached;
      rethrow;
    }
  }
}

class Catalog extends StatefulWidget {
  final VoidCallback onTheme;
  const Catalog({super.key, required this.onTheme});
  @override
  State<Catalog> createState() => _CatalogState();
}

class _CatalogState extends State<Catalog> {
  final search = TextEditingController();
  final scroll = ScrollController();
  final List<Pokemon> items = [];
  List<Pokemon> favoriteItems = [];
  Set<int> favorites = {};
  int offset = 0, tab = 0;
  bool loading = false, more = true;
  String? error;
  @override
  void initState() {
    super.initState();
    _load();
    scroll.addListener(() => _loadMore());
    _refreshFavorites();
  }

  Future<void> _refreshFavorites() async {
    favorites = await Store.instance.favorites();
    favoriteItems = (await Future.wait(
      favorites.map((id) async {
        try {
          return await Api.detail('$id');
        } catch (_) {
          return null;
        }
      }),
    )).whereType<Pokemon>().toList();
    if (mounted) setState(() {});
  }

  Future<void> _load({bool reset = false}) async {
    if (loading || (!more && !reset)) return;
    setState(() => loading = true);
    if (reset) {
      offset = 0;
      items.clear();
      more = true;
    }
    try {
      final list = await Api.page(offset);
      if (mounted)
        setState(() {
          items.addAll(list);
          offset += list.length;
          more = list.length == 20;
          error = null;
        });
    } catch (e) {
      if (mounted)
        setState(() => error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void _loadMore() {
    if (scroll.position.pixels > scroll.position.maxScrollExtent - 300) _load();
  }

  Future<void> _search() async {
    final q = search.text.trim();
    if (q.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Digite um nome ou número.')),
      );
      return;
    }
    setState(() => loading = true);
    try {
      final p = await Api.detail(q);
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => Details(pokemon: p, onChanged: _refreshFavorites),
        ),
      );
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  void dispose() {
    search.dispose();
    scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = tab == 0 ? items : favoriteItems;
    return Scaffold(
      backgroundColor: const Color(0xffe8ebed),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final deviceHeight = constraints.maxHeight.clamp(0, 920).toDouble();
            final deviceWidth = constraints.maxWidth
                .clamp(0, deviceHeight * .58)
                .clamp(0, 500)
                .toDouble();
            return Center(
              child: SizedBox(
                width: deviceWidth,
                height: deviceHeight,
                child: PokedexShell(
                  onTheme: widget.onTheme,
                  onDiary: _openDiary,
                  onTools: _tools,
                  showingFavorites: tab == 1,
                  onFavorites: () => setState(() => tab = tab == 1 ? 0 : 1),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: search,
                                onSubmitted: (_) => _search(),
                                decoration: InputDecoration(
                                  hintText: 'Nome ou número',
                                  prefixIcon: const Icon(Icons.search),
                                  filled: true,
                                  fillColor: Colors.white,
                                  contentPadding: const EdgeInsets.symmetric(
                                    vertical: 8,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(12),
                                    borderSide: const BorderSide(
                                      color: Color(0xffc8cccf),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            SizedBox(
                              height: 48,
                              child: FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xffd92731),
                                  foregroundColor: Colors.white,
                                ),
                                onPressed: _search,
                                child: const Text(
                                  'BUSCAR',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: Row(
                          children: [
                            _screenTab(
                              'CATÁLOGO',
                              tab == 0,
                              () => setState(() => tab = 0),
                            ),
                            const SizedBox(width: 8),
                            _screenTab(
                              'FAVORITOS',
                              tab == 1,
                              () => setState(() => tab = 1),
                            ),
                            const Spacer(),
                            Text(
                              '${shown.length} REGISTROS',
                              style: const TextStyle(
                                fontSize: 9,
                                letterSpacing: .7,
                                color: Color(0xff53585b),
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: error != null && items.isEmpty
                            ? Center(
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(error!, textAlign: TextAlign.center),
                                    TextButton(
                                      onPressed: () => _load(reset: true),
                                      child: const Text('Tentar novamente'),
                                    ),
                                  ],
                                ),
                              )
                            : GridView.builder(
                                controller: scroll,
                                padding: const EdgeInsets.all(12),
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                      crossAxisCount:
                                          MediaQuery.sizeOf(context).width >
                                              1050
                                          ? 3
                                          : 2,
                                      childAspectRatio: .82,
                                      crossAxisSpacing: 10,
                                      mainAxisSpacing: 10,
                                    ),
                                itemCount:
                                    shown.length +
                                    (tab == 0 && loading ? 1 : 0),
                                itemBuilder: (context, i) {
                                  if (i >= shown.length)
                                    return const Center(
                                      child: CircularProgressIndicator(),
                                    );
                                  final p = shown[i];
                                  return PokemonCard(
                                    pokemon: p,
                                    favorite: favorites.contains(p.id),
                                    onTap: () async {
                                      try {
                                        final full = await Api.detail(
                                          '${p.id}',
                                        );
                                        if (!mounted) return;
                                        await Navigator.push(
                                          context,
                                          MaterialPageRoute(
                                            builder: (_) => Details(
                                              pokemon: full,
                                              onChanged: _refreshFavorites,
                                            ),
                                          ),
                                        );
                                      } catch (e) {
                                        if (mounted)
                                          ScaffoldMessenger.of(
                                            context,
                                          ).showSnackBar(
                                            SnackBar(
                                              content: Text(
                                                'Detalhes indisponíveis: ${e.toString()}',
                                              ),
                                            ),
                                          );
                                      }
                                    },
                                    onFavorite: () async {
                                      await Store.instance.toggle(p);
                                      await _refreshFavorites();
                                    },
                                  );
                                },
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _screenTab(String label, bool selected, VoidCallback onPressed) =>
      TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          foregroundColor: selected ? Colors.white : const Color(0xff34383b),
          backgroundColor: selected
              ? const Color(0xff3d4447)
              : const Color(0xffd6d9da),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        ),
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w900,
            letterSpacing: .5,
          ),
        ),
      );

  Future<void> _openDiary() async {
    if (kIsWeb) {
      _notice('O diário está disponível no aplicativo instalado.');
      return;
    }
    final existing = await Store.instance.secure.read(key: 'diary_pin');
    final pin = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          existing == null ? 'Criar PIN do diário' : 'Acessar diário',
        ),
        content: TextField(
          controller: pin,
          keyboardType: TextInputType.number,
          obscureText: true,
          maxLength: 4,
          decoration: const InputDecoration(labelText: 'PIN de 4 dígitos'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Continuar'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (!RegExp(r'^\d{4}$').hasMatch(pin.text)) {
      _notice('O PIN deve ter quatro dígitos.');
      return;
    }
    if (existing == null) {
      await Store.instance.secure.write(key: 'diary_pin', value: pin.text);
    } else if (existing != pin.text) {
      _notice('PIN incorreto.');
      return;
    }
    if (mounted)
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => Diary(onChanged: () => setState(() {})),
        ),
      );
  }

  Future<void> _tools() async {
    final action = await showModalBottomSheet<int>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.contacts),
              title: const Text('Contatos'),
              onTap: () => Navigator.pop(c, 0),
            ),
            ListTile(
              leading: const Icon(Icons.calendar_month),
              title: const Text('Calendário · próximos 7 dias'),
              onTap: () => Navigator.pop(c, 1),
            ),
          ],
        ),
      ),
    );
    if (action == null) return;
    try {
      String result;
      if (action == 0) {
        final permission = await FlutterContacts.permissions.request(
          PermissionType.read,
        );
        if (permission != PermissionStatus.granted &&
            permission != PermissionStatus.limited) {
          result = 'Acesso aos contatos negado.';
        } else {
          final contacts = await FlutterContacts.getAll(
            properties: {ContactProperty.phone},
          );
          result = contacts.isEmpty
              ? 'Nenhum contato disponível.'
              : contacts
                    .take(40)
                    .map(
                      (e) =>
                          '${e.displayName}${e.phones.isEmpty ? '' : ' · ${e.phones.first.number}'}',
                    )
                    .join('\n');
        }
      } else {
        final plugin = DeviceCalendarPlugin();
        final permission = await plugin.hasPermissions();
        if (!(permission.data ?? false)) {
          final req = await plugin.requestPermissions();
          if (!(req.data ?? false))
            throw Exception('Acesso ao calendário negado.');
        }
        final now = DateTime.now();
        final calendars = await plugin.retrieveCalendars();
        final ids = (calendars.data ?? [])
            .map((e) => e.id)
            .whereType<String>()
            .toList();
        final allEvents = <Event>[];
        for (final id in ids) {
          final events = await plugin.retrieveEvents(
            id,
            RetrieveEventsParams(
              startDate: DateTime(now.year, now.month, now.day),
              endDate: DateTime(now.year, now.month, now.day + 7),
            ),
          );
          allEvents.addAll(events.data ?? []);
        }
        final list = allEvents;
        list.sort((a, b) {
          if (a.start == null) return b.start == null ? 0 : -1;
          if (b.start == null) return 1;
          return a.start!.compareTo(b.start!);
        });
        result = list.isEmpty
            ? 'Nenhum compromisso nos próximos sete dias.'
            : list
                  .where((e) => e.title != null)
                  .map(
                    (e) =>
                        '${e.start?.toLocal() ?? 'Dia inteiro'} · ${e.title}',
                  )
                  .join('\n');
      }
      if (mounted)
        showDialog(
          context: context,
          builder: (_) => AlertDialog(
            title: Text(action == 0 ? 'Contatos' : 'Calendário'),
            content: SingleChildScrollView(child: Text(result)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Fechar'),
              ),
            ],
          ),
        );
    } catch (e) {
      _notice(e.toString().replaceFirst('Exception: ', ''));
    }
  }

  void _notice(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
}

class PokedexShell extends StatelessWidget {
  final Widget child;
  final VoidCallback onTheme, onDiary, onTools, onFavorites;
  final bool showingFavorites;

  const PokedexShell({
    super.key,
    required this.child,
    required this.onTheme,
    required this.onDiary,
    required this.onTools,
    required this.onFavorites,
    required this.showingFavorites,
  });

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.all(8),
    padding: const EdgeInsets.fromLTRB(10, 12, 10, 10),
    decoration: BoxDecoration(
      color: const Color(0xffd9232e),
      borderRadius: BorderRadius.circular(34),
      border: Border.all(color: const Color(0xff17191a), width: 4),
      boxShadow: const [
        BoxShadow(
          color: Color(0x55000000),
          blurRadius: 16,
          offset: Offset(0, 8),
        ),
        BoxShadow(
          color: Color(0x55ffffff),
          blurRadius: 0,
          offset: Offset(-3, -3),
        ),
      ],
    ),
    child: Column(
      children: [
        SizedBox(
          height: 70,
          child: Row(
            children: [
              Container(
                width: 62,
                height: 62,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xff17191a), width: 3),
                ),
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xff0aaee0),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: const Color(0xff17191a),
                      width: 2,
                    ),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x77000000),
                        blurRadius: 4,
                        offset: Offset(2, 3),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 14),
              const _StatusLight(color: Color(0xffe9282e)),
              const SizedBox(width: 8),
              const _StatusLight(color: Color(0xffffd324)),
              const SizedBox(width: 8),
              const _StatusLight(color: Color(0xff16b84e)),
              const Spacer(),
              const Text(
                'POKÉDEX',
                style: TextStyle(
                  color: Color(0xff17191a),
                  fontSize: 17,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 2,
                ),
              ),
              const SizedBox(width: 8),
            ],
          ),
        ),
        SizedBox(
          height: 20,
          child: CustomPaint(
            size: Size.infinite,
            painter: _CircuitTracePainter(),
          ),
        ),
        Expanded(
          child: Container(
            padding: const EdgeInsets.fromLTRB(8, 5, 8, 8),
            decoration: BoxDecoration(
              color: const Color(0xfff2f2f0),
              borderRadius: BorderRadius.circular(21),
              border: Border.all(color: const Color(0xff17191a), width: 3),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x55000000),
                  blurRadius: 3,
                  offset: Offset(2, 3),
                ),
              ],
            ),
            child: Column(
              children: [
                SizedBox(
                  height: 15,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: Color(0xffe82932),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 9),
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: Color(0xffe82932),
                          shape: BoxShape.circle,
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: Material(
                      color: const Color(0xffd9ddde),
                      child: child,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 68,
          child: Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: const Color(0xff55595b),
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0xff17191a), width: 3),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x66000000),
                      blurRadius: 2,
                      offset: Offset(1, 2),
                    ),
                  ],
                ),
                child: IconButton(
                  tooltip: 'Alternar tema',
                  padding: EdgeInsets.zero,
                  onPressed: onTheme,
                  icon: const Icon(
                    Icons.brightness_6,
                    size: 19,
                    color: Color(0xffe6e6e6),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              _ConsoleAction(
                label: 'DIÁRIO',
                icon: Icons.menu_book,
                onPressed: onDiary,
              ),
              const SizedBox(width: 4),
              _ConsoleAction(
                label: 'EXTRAS',
                icon: Icons.explore,
                onPressed: onTools,
              ),
              const Spacer(),
              Container(
                width: 54,
                height: 44,
                decoration: BoxDecoration(
                  color: showingFavorites
                      ? const Color(0xff27a9a0)
                      : const Color(0xff39b74a),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xff17191a), width: 3),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x55000000),
                      blurRadius: 2,
                      offset: Offset(1, 2),
                    ),
                  ],
                ),
                child: IconButton(
                  tooltip: showingFavorites
                      ? 'Abrir catálogo'
                      : 'Abrir favoritos',
                  onPressed: onFavorites,
                  icon: Icon(
                    showingFavorites ? Icons.catching_pokemon : Icons.favorite,
                    color: const Color(0xff173d21),
                    size: 22,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              const _DPad(),
            ],
          ),
        ),
      ],
    ),
  );
}

class _StatusLight extends StatelessWidget {
  final Color color;
  const _StatusLight({required this.color});
  @override
  Widget build(BuildContext context) => Container(
    width: 17,
    height: 17,
    decoration: BoxDecoration(
      color: color,
      shape: BoxShape.circle,
      border: Border.all(color: const Color(0xff17191a), width: 2),
      boxShadow: const [
        BoxShadow(
          color: Color(0x55000000),
          blurRadius: 2,
          offset: Offset(1, 2),
        ),
      ],
    ),
  );
}

class _ConsoleAction extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback onPressed;
  const _ConsoleAction({
    required this.label,
    required this.icon,
    required this.onPressed,
  });
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 50,
    height: 23,
    child: OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 11),
      label: Text(
        label,
        style: const TextStyle(fontSize: 7, fontWeight: FontWeight.w900),
      ),
      style: OutlinedButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        foregroundColor: const Color(0xff17191a),
        backgroundColor: const Color(0xff15b8a6),
        side: const BorderSide(color: Color(0xff17191a), width: 2),
        shape: const StadiumBorder(),
      ),
    ),
  );
}

class _DPad extends StatelessWidget {
  const _DPad();
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 50,
    height: 50,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: 17,
          height: 50,
          decoration: BoxDecoration(
            color: const Color(0xff55595b),
            border: Border.all(color: const Color(0xff17191a), width: 2),
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        Container(
          width: 50,
          height: 17,
          decoration: BoxDecoration(
            color: const Color(0xff55595b),
            border: Border.all(color: const Color(0xff17191a), width: 2),
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        Container(
          width: 13,
          height: 13,
          decoration: BoxDecoration(
            color: const Color(0xff55595b),
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xff17191a), width: 2),
          ),
        ),
        const Positioned(
          top: 0,
          child: Icon(
            Icons.keyboard_arrow_up,
            size: 17,
            color: Color(0xff17191a),
          ),
        ),
        const Positioned(
          bottom: 0,
          child: Icon(
            Icons.keyboard_arrow_down,
            size: 17,
            color: Color(0xff17191a),
          ),
        ),
        const Positioned(
          left: 0,
          child: Icon(
            Icons.keyboard_arrow_left,
            size: 17,
            color: Color(0xff17191a),
          ),
        ),
        const Positioned(
          right: 0,
          child: Icon(
            Icons.keyboard_arrow_right,
            size: 17,
            color: Color(0xff17191a),
          ),
        ),
      ],
    ),
  );
}

class _CircuitTracePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = const Color(0xff17191a)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final path = Path()
      ..moveTo(0, size.height - 4)
      ..lineTo(size.width * .38, size.height - 4)
      ..lineTo(size.width * .56, 3)
      ..lineTo(size.width, 3);
    canvas.drawPath(path, line);
    final redLine = Paint()
      ..color = const Color(0xffaa1820)
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;
    final inner = Path()
      ..moveTo(0, size.height - 8)
      ..lineTo(size.width * .37, size.height - 8)
      ..lineTo(size.width * .55, 0)
      ..lineTo(size.width, 0);
    canvas.drawPath(inner, redLine);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class PokemonCard extends StatelessWidget {
  final Pokemon pokemon;
  final bool favorite;
  final VoidCallback onTap, onFavorite;
  const PokemonCard({
    super.key,
    required this.pokemon,
    required this.favorite,
    required this.onTap,
    required this.onFavorite,
  });
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(22),
    child: Card(
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: Stack(
        children: [
          Positioned(
            right: -26,
            top: -25,
            child: Icon(
              Icons.catching_pokemon,
              size: 120,
              color: Theme.of(context).colorScheme.primary
                  .withValues(alpha: .07),
            ),
          ),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Image.network(
                    pokemon.sprite,
                    fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) =>
                        const Icon(Icons.catching_pokemon, size: 80),
                  ),
                ),
              ),
              Text(
                '#${pokemon.id.toString().padLeft(3, '0')}',
                style: TextStyle(
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                pokemon.name.toUpperCase(),
                style: const TextStyle(
                  fontWeight: FontWeight.w900,
                  letterSpacing: .5,
                ),
              ),
              const SizedBox(height: 12),
            ],
          ),
          Positioned(
            right: 4,
            top: 4,
            child: IconButton(
              onPressed: onFavorite,
              icon: Icon(
                favorite ? Icons.favorite : Icons.favorite_border,
                color: favorite ? Colors.red : null,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class Details extends StatelessWidget {
  final Pokemon pokemon;
  final VoidCallback onChanged;
  const Details({super.key, required this.pokemon, required this.onChanged});
  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Scaffold(
      appBar: AppBar(
        title: Text('#${pokemon.id.toString().padLeft(3, '0')}'),
        actions: [
          IconButton(
            onPressed: () async {
              await Store.instance.toggle(pokemon);
              onChanged();
            },
            icon: const Icon(Icons.favorite_border),
          ),
          IconButton(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => EntryForm(pokemon: pokemon)),
            ),
            icon: const Icon(Icons.add),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          if (pokemon.offline)
            const Card(
              child: ListTile(
                leading: Icon(Icons.cloud_off),
                title: Text('Exibindo informações salvas neste dispositivo.'),
              ),
            ),
          Container(
            height: 280,
            decoration: BoxDecoration(
              color: color.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(32),
            ),
            child: Image.network(
              pokemon.sprite,
              errorBuilder: (_, __, ___) =>
                  const Icon(Icons.catching_pokemon, size: 140),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            pokemon.name.toUpperCase(),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineMedium
                ?.copyWith(fontWeight: FontWeight.w900),
          ),
          const SizedBox(height: 18),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: pokemon.types
                .map((e) => Chip(label: Text(e.toUpperCase())))
                .toList(),
          ),
          const SizedBox(height: 18),
          _info(
            context,
            'Altura',
            '${(pokemon.height / 10).toStringAsFixed(1)} m',
          ),
          _info(
            context,
            'Peso',
            '${(pokemon.weight / 10).toStringAsFixed(1)} kg',
          ),
          _info(context, 'Habilidades', pokemon.abilities.join(', ')),
          const SizedBox(height: 16),
          FilledButton.icon(
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => EntryForm(pokemon: pokemon)),
            ),
            icon: const Icon(Icons.note_add),
            label: const Text('Adicionar ao diário'),
          ),
        ],
      ),
    );
  }
}

Widget _info(BuildContext c, String label, String value) => Card(
  child: ListTile(
    title: Text(label, style: Theme.of(c).textTheme.labelLarge),
    subtitle: Text(
      value.isEmpty ? '—' : value,
      style: Theme.of(c).textTheme.titleMedium,
    ),
  ),
);

class Diary extends StatefulWidget {
  final VoidCallback onChanged;
  const Diary({super.key, required this.onChanged});
  @override
  State<Diary> createState() => _DiaryState();
}

class _DiaryState extends State<Diary> {
  List<DiaryEntry> data = [];
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    data = await Store.instance.entries();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Diário da coleção')),
    body: data.isEmpty
        ? const Center(child: Text('Seu diário ainda está vazio.'))
        : ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: data.length,
            itemBuilder: (c, i) {
              final e = data[i];
              return Card(
                child: ListTile(
                  leading: e.photo == null
                      ? const Icon(Icons.collections_bookmark)
                      : Image.file(
                          File(e.photo!),
                          width: 54,
                          height: 54,
                          fit: BoxFit.cover,
                        ),
                  title: Text(e.title),
                  subtitle: Text(
                    '${e.pokemonName} · ${e.createdAt}\n${e.description}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  isThreeLine: true,
                  onTap: () => _edit(e),
                  trailing: IconButton(
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () async {
                      await Store.instance.delete(e.id!);
                      await _load();
                    },
                  ),
                ),
              );
            },
          ),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: () => _edit(null),
      icon: const Icon(Icons.add),
      label: const Text('Novo registro'),
    ),
  );
  Future<void> _edit(DiaryEntry? e) async {
    final changed = await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => EntryForm(pokemon: null, entry: e)),
    );
    if (changed == true) {
      await _load();
      widget.onChanged();
    }
  }
}

class EntryForm extends StatefulWidget {
  final Pokemon? pokemon;
  final DiaryEntry? entry;
  const EntryForm({super.key, this.pokemon, this.entry});
  @override
  State<EntryForm> createState() => _EntryFormState();
}

class _EntryFormState extends State<EntryForm> {
  final key = GlobalKey<FormState>();
  late TextEditingController title, description, pokemonName;
  String? photo;
  double? lat, lon;
  bool saving = false;
  @override
  void initState() {
    super.initState();
    final e = widget.entry;
    title = TextEditingController(text: e?.title);
    description = TextEditingController(text: e?.description);
    pokemonName = TextEditingController(
      text: widget.pokemon?.name ?? e?.pokemonName ?? '',
    );
    photo = e?.photo;
    lat = e?.lat;
    lon = e?.lon;
  }

  @override
  void dispose() {
    title.dispose();
    description.dispose();
    pokemonName.dispose();
    super.dispose();
  }

  Future<void> _image(ImageSource source) async {
    try {
      final image = await ImagePicker().pickImage(
        source: source,
        imageQuality: 82,
      );
      if (image == null) return;
      final dir = await getApplicationDocumentsDirectory();
      final saved = await File(image.path).copy(
        p.join(
          dir.path,
          'photo_${DateTime.now().microsecondsSinceEpoch}${p.extension(image.path)}',
        ),
      );
      setState(() => photo = saved.path);
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Não foi possível anexar a imagem.')),
        );
    }
  }

  Future<void> _location() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled())
        throw Exception('Localização indisponível.');
      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied)
        perm = await Geolocator.requestPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever)
        throw Exception('Acesso à localização negado.');
      final pos = await Geolocator.getCurrentPosition();
      setState(() {
        lat = pos.latitude;
        lon = pos.longitude;
      });
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
    }
  }

  Future<void> _save() async {
    if (!key.currentState!.validate()) return;
    setState(() => saving = true);
    final e = widget.entry;
    await Store.instance.save(
      DiaryEntry(
        id: e?.id,
        pokemonId: widget.pokemon?.id ?? e?.pokemonId,
        pokemonName: pokemonName.text.trim().isEmpty
            ? 'Coleção'
            : pokemonName.text.trim(),
        title: title.text.trim(),
        description: description.text.trim(),
        createdAt:
            e?.createdAt ??
            DateTime.now().toLocal().toString().substring(0, 16),
        photo: photo,
        lat: lat,
        lon: lon,
      ),
    );
    if (mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.entry == null ? 'Novo registro' : 'Editar registro'),
    ),
    body: Form(
      key: key,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          TextFormField(
            controller: pokemonName,
            decoration: const InputDecoration(
              labelText: 'Pokémon (opcional)',
              prefixIcon: Icon(Icons.catching_pokemon),
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: title,
            decoration: const InputDecoration(
              labelText: 'Título',
              prefixIcon: Icon(Icons.title),
            ),
            validator: (v) =>
                v == null || v.trim().isEmpty ? 'Informe um título.' : null,
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: description,
            minLines: 4,
            maxLines: 7,
            decoration: const InputDecoration(
              labelText: 'Descrição',
              alignLabelWithHint: true,
            ),
            validator: (v) =>
                v == null || v.trim().isEmpty ? 'Informe uma descrição.' : null,
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _image(ImageSource.camera),
                icon: const Icon(Icons.camera_alt),
                label: const Text('Câmera'),
              ),
              OutlinedButton.icon(
                onPressed: () => _image(ImageSource.gallery),
                icon: const Icon(Icons.photo_library),
                label: const Text('Galeria'),
              ),
              OutlinedButton.icon(
                onPressed: _location,
                icon: const Icon(Icons.location_on),
                label: Text(lat == null ? 'Localização' : 'Local salvo'),
              ),
            ],
          ),
          if (photo != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Image.file(File(photo!), height: 180, fit: BoxFit.contain),
            ),
          if (lat != null)
            Text(
              'Coordenadas: ${lat!.toStringAsFixed(5)}, ${lon!.toStringAsFixed(5)}',
            ),
          const SizedBox(height: 20),
          FilledButton(
            onPressed: saving ? null : _save,
            child: Text(saving ? 'Salvando…' : 'Salvar registro'),
          ),
        ],
      ),
    ),
  );
}
