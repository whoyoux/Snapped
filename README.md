# whxx_screenshot

Lekka aplikacja na macOS (pasek menu + okno historii), która zastępuje systemowe narzędzie do zrzutów ekranu.

- **Zrzuty i nagrania zaznaczonego obszaru** – bez pływającej miniaturki i bez opóźnienia.
- **Od razu do wybranego folderu i do schowka** – zrzut jako obraz PNG, nagranie jako plik `.mp4`.
- **Historia** – siatka miniatur; dwuklik otwiera, ⌘C kopiuje, Delete przenosi do kosza, przeciągnij do innej apki.

## Skróty

| Skrót | Akcja |
|---|---|
| ⌘⇧4 | Zrzut zaznaczonego obszaru (spacja = tryb okna, Esc = anuluj) |
| ⌘⇧3 | Zrzut całego ekranu (tego, na którym jest kursor) |
| ⌘⇧5 | Nagrywanie: zaznacz obszar (klik = cały ekran) → nagrywa; ponownie ⌘⇧5 = stop |

Podczas nagrywania obszar ma czerwoną przerywaną ramkę, a pod nim jest przycisk **Stop** z licznikiem (nie pojawiają się na filmie). Czas nagrania widać też w pasku menu.

## Instalacja

Wymaga macOS 15+ i Xcode / Command Line Tools.

```sh
./build.sh --install   # buduje i instaluje do ~/Applications, potem uruchamia
```

Przy pierwszym uruchomieniu:

1. **Ustawienia → System → Nagrywanie ekranu → Nadaj…** – bez tego zrzuty pokazują tylko tapetę.
2. **Ustawienia → Skróty → Przejmij skróty** – wyłącza systemowe ⌘⇧3/4/5, żeby trafiały do tej aplikacji
   (przycisk „Przywróć systemowe” cofa zmianę). Czasem potrzebne jest ponowne zalogowanie.

> Aplikacja jest podpisywana ad-hoc, więc po każdym przebudowaniu macOS może ponownie zapytać o uprawnienie do nagrywania ekranu.

## Ustawienia

- folder zapisu (domyślnie `~/Pictures/Screenshots`), kopiowanie do schowka, dźwięki, długość historii
- nagrywanie: 30/60 fps, kursor, dźwięk systemowy, mikrofon
- uruchamianie przy logowaniu

## Jak to działa

- Zrzuty: systemowe `/usr/sbin/screencapture -i` (bez miniaturki), zapis prosto do folderu.
- Nagrania: własna nakładka do zaznaczania obszaru + ScreenCaptureKit (`SCStream` z `sourceRect` i `SCRecordingOutput` → H.264 `.mp4`).
- Skróty globalne: Carbon `RegisterEventHotKey` (bez uprawnień dostępności).
