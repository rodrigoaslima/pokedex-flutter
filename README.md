# Pokédex

Aplicativo Flutter com catálogo da PokéAPI, detalhes, favoritos e diário de coleção.

## Requisitos

- Flutter 3.47 ou superior
- Android SDK para Android
- Chrome para Web
- Linux: `clang`, `cmake`, `ninja-build`, `pkg-config` e `libgtk-3-dev`
- Windows: Flutter instalado em um ambiente Windows com Visual Studio e o workload de desenvolvimento Desktop com C++

## Executar

```sh
flutter pub get
flutter run -d chrome
flutter run -d linux
flutter run -d windows
flutter run -d android
```

## Gerar builds

```sh
flutter build web
flutter build linux
flutter build windows
flutter build apk --release
```

O catálogo consulta a PokéAPI. Favoritos do navegador ficam nas preferências locais. No Android, Linux e Windows, favoritos, cache de detalhes e registros do diário são armazenados em SQLite. O PIN fica no armazenamento seguro e fotos selecionadas são copiadas para o diretório persistente do aplicativo.
