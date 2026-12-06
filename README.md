# Pokédex

Aplicativo Flutter com catálogo da PokéAPI, detalhes, favoritos e diário de coleção.

## Requisitos

- Flutter 3.47 ou superior
- Node.js e npm para usar os atalhos `npm run`
- Android SDK para Android
- Chrome para Web
- Linux: `clang`, `cmake`, `ninja-build`, `pkg-config` e `libgtk-3-dev`
- Windows: Flutter instalado em um ambiente Windows com Visual Studio e o workload de desenvolvimento Desktop com C++

## Executar na Web

```sh
flutter pub get
npm run web
```

O comando inicia o Flutter Web no Chrome com recarga automática durante o desenvolvimento. Para iniciar o servidor Web na porta 3000 e abrir o endereço manualmente no navegador, use `npm run web:server`.

## Executar em outras plataformas

```sh
flutter run -d linux
flutter run -d windows
flutter run -d android
```

## Gerar builds

```sh
npm run web:build
flutter build linux
flutter build windows
flutter build apk --release
```

O catálogo consulta a PokéAPI. Favoritos do navegador ficam nas preferências locais. No Android, Linux e Windows, favoritos, cache de detalhes e registros do diário são armazenados em SQLite. O PIN fica no armazenamento seguro e fotos selecionadas são copiadas para o diretório persistente do aplicativo.
