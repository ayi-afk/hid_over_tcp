# Wirtualna klawiatura i mysz po TCP (HID przez Interception)

Program w V na Windows: przyjmuje połączenia TCP i zamienia odebrany strumień komend na
wciśnięcia klawiszy, przyciski, ruch i kółko myszy. Wejście trafia do systemu **wyłącznie przez
sterownik Interception**, czyli jako zdarzenia sprzętowe urządzenia HID. Program nie używa SendInput.

## Szybki start

1. `.\build.ps1` buduje `bin\vinput_server.exe` i `bin\vinput_client.exe` (potrzebny kompilator V).
2. Uruchom `bin\vinput_server.exe` i kliknij **Zainstaluj sterownik**. Pojawi się okno UAC.
   Potem **zrestartuj komputer**.
   Zamiast przycisku możesz użyć `install_intercept.bat` / `uninstall_intercept.bat`.
3. Po restarcie pasek sterownika w oknie jest zielony: `HID przez Interception: klawiatura N, mysz M`.
4. Skopiuj token (przycisk **Kopiuj**) i połącz klienta, np.:
   ```powershell
   bin\vinput_client.exe --token <UUID> --name test "sleep 3000; tap A 50; move 100 0"
   ```

## Jak działa Interception

- Instalator wkłada dwa podpisane sterowniki jądra, `keyboard.sys` i `mouse.sys`, jako filtr
  w stos **każdej** klawiatury i myszy. Filtr siedzi między sterownikiem HID (`kbdhid`/`mouhid`)
  a sterownikiem klasy (`kbdclass`/`mouclass`).
- `interception_send()` podaje do sterownika klasy pakiet (skankod albo ruch i przyciski myszy)
  tak, jakby przyszedł z fizycznego urządzenia. Raw Input, DirectInput i komunikaty okien widzą
  go jako wejście sprzętowe, bez flagi „injected”.
- Nie powstaje nowe urządzenie. Program wysyła przez **jedną** wybraną klawiaturę i **jedną**
  mysz, więc nic się nie dubluje. Fizyczne wejście przechodzi bez zmian, bo program niczego
  nie przechwytuje.
- Urządzenie wybierasz w `vinput_config.json`: `keyboard_device` / `mouse_device` = 1..10,
  0 = pierwsze wykryte. Listę wykrytych urządzeń program wypisuje w logu przy starcie.
- `interception.dll` i `install-interception.exe` są **wkompilowane w exe** i wypakowywane do
  `%TEMP%\vinput_interception`. Oryginały leżą w `third_party/interception` (wydanie v1.0.1).
- Ograniczenia:
  - instalacja i odinstalowanie wymagają administratora i restartu;
  - znany błąd: po wielu podłączeniach i odłączeniach urządzeń USB nowe urządzenia mogą
    przestać działać aż do restartu;
  - licencja LGPL tylko do użytku niekomercyjnego (`third_party/interception/licenses`);
  - niektóre gry z anty-cheatem nie startują, gdy sterownik jest załadowany.

## Okno programu

- Status nasłuchu i liczba klientów, stan sterownika, przyciski instalacji i odinstalowania.
- **Port** i **Tylko localhost**: zaznaczone = `127.0.0.1`, odznaczone = `0.0.0.0` (dowolny host).
  Przełącznik działa od razu: restartuje nasłuch i rozłącza klientów.
- **Token (UUID)**: generowany raz przy pierwszym starcie i zapisywany. Można go edytować
  i zapisać przyciskiem **Zapisz ustawienia**, wygenerować od nowa (**Nowy UUID**) albo skopiować.
- **Maks. wciśnięcie [s]**: watchdog puszcza klawisz trzymany dłużej. Domyślnie 60 s.
- **RESET**: puszcza wszystkie klawisze i przyciski, zarówno śledzone przez program, jak i te,
  które Windows widzi jako wciśnięte.
- **Tabela klientów**: ID, nazwa, IP:port, czas połączenia, liczba komend, liczba wciśniętych
  klawiszy. Przyciski **Wyrzuć zaznaczonego** i **Wyrzuć wszystkich**.
- **Test – wyślij do siebie**: GUI łączy się po TCP z `127.0.0.1` jako klient `self-test`
  i wysyła tap, wciśnięcie, puszczenie, ruch myszy albo kółko. **Opóźnienie [s]** daje czas
  na przełączenie się do docelowego okna.
- Log w oknie i w pliku `vinput.log` obok exe.

Gdy klient się rozłączy albo zostanie wyrzucony, program puszcza klawisze, które ten klient trzymał.

## Protokół

### 1. Handshake (klient → serwer)

```
[N: 1 bajt, 1..31][nazwa: N bajtów UTF-8][token: 16 bajtów - UUID binarnie]
```

Token to UUID z okna w postaci 16 bajtów, w kolejności zapisu tekstowego
(`f968c9a0-9908-...` daje bajty `F9 68 C9 A0 99 08 ...`).
Serwer odpowiada 1 bajtem: `0x01` = OK, `0x00` = odrzucony (i rozłącza).
Na handshake jest 5 s.

### 2. Strumień komend: słowa 16-bitowe, big-endian `[hi][lo]`

`lo` = kod klawisza w formacie Windows Virtual-Key. Przyciski myszy:
`0x01` lewy, `0x02` prawy, `0x04` środkowy, `0x05` X1, `0x06` X2.

| `hi` (bity)   | znaczenie |
|---------------|-----------|
| `0000 0001`   | wciśnij `lo` |
| `0000 0000`   | puść `lo` |
| `10DD DDDD`   | tap: wciśnij, trzymaj `D × 10 ms` (0..630 ms), puść. Strumień tego klienta czeka na koniec tapu |
| `0100 0000`   | komenda rozszerzona, `lo` = opcode, po niej argumenty |

Komendy rozszerzone (`hi = 0x40`). Argumenty to big-endian:

| opcode | argumenty | znaczenie |
|--------|-----------|-----------|
| `0x00` | – | puść wszystko (jak RESET) |
| `0x01` | `i16 dx, i16 dy` | ruch myszy względny |
| `0x02` | `i16 delta` | kółko pionowe (120 = jeden ząbek) |
| `0x03` | `i16 delta` | kółko poziome |
| `0x04` | `u16 ms` | pauza w strumieniu tego klienta |
| `0x05` | – | ping, serwer odsyła `40 05` |

Każdy inny bajt `hi` (np. `0x02`, `0xC0`) albo nieznany opcode jest traktowany jako błąd:
serwer rozłącza klienta i zapisuje powód w logu.

### Przykład w Pythonie

```python
import socket, uuid, struct, time
TOKEN = "wklej-token-z-okna"
s = socket.create_connection(("127.0.0.1", 28700))
name = b"python"
s.sendall(bytes([len(name)]) + name + uuid.UUID(TOKEN).bytes)
assert s.recv(1) == b"\x01", "zły token"
s.sendall(bytes([0x80 | 5, 0x41]))                       # tap A 50 ms
s.sendall(bytes([0x01, 0xA0]) + bytes([0x00, 0xA0]))     # wciśnij i puść LSHIFT
s.sendall(bytes([0x40, 0x01]) + struct.pack(">hh", 100, -20))  # ruch myszy
time.sleep(0.2); s.close()
```

## Klient w V do skopiowania: `GameSimulation`

Jeden plik [client_v/game_simulation.v](client_v/game_simulation.v), bez zależności od reszty
projektu. Jest **asynchroniczny i nic nie czeka na odpowiedź**:
- `new()` wraca od razu, a łączy się wątek w tle;
- komendy trafiają do kolejki;
- pongi i odpowiedź autoryzacji odbiera osobny wątek.

Czekasz tylko wtedy, gdy sam wywołasz `sync()` / `flush()`. Błędy z tła trafiają do
`on_error` i `last_error()`.

```v
mut g := GameSimulation.new('127.0.0.1', 28700, 'bot-1', 'TOKEN-UUID')!
defer { g.close() }
g.tap('A', 50)!
g.combo(['LCTRL', 'C'], 30)!
g.move(100, -20)!
ch := g.sync_async()   // nie blokuje; r := <-ch gdy potrzebujesz potwierdzenia wykonania
```

## Klient konsolowy

```
vinput_client --token <UUID> [--host 127.0.0.1] [--port 28700] [--name klient] ["komenda; komenda ..."]
```
Bez komend klient działa interaktywnie i czyta je ze stdin. Dostępne komendy: `tap A 50`,
`press LSHIFT`, `release LSHIFT`, `move 100 -20`, `wheel 120`, `hwheel 120`, `sleep 500`,
`reset`, `ping`, `raw 01 41`. Klawisze podajesz jako `A`, `7`, `F5`, `NUM3`, `SPACE`, `ENTER`,
`LBUTTON`, `0x41` itd. (pełna lista w `vinput/keys.v`).

## Struktura

| plik | zawartość |
|------|-----------|
| `main.v` | start programu, wątki |
| `server.v` | nasłuch TCP, handshake, klienci, wyrzucanie, watchdog, „wyślij do siebie” |
| `input.v` | Interception: ładowanie, wybór urządzenia, skankody, śledzenie wciśnięć |
| `driver.v` | wbudowane pliki sterownika, instalacja i odinstalowanie z UAC |
| `gui.v`, `win32.c.v` | okno Win32 |
| `config.v` | `vinput_config.json` (port, localhost_only, token, max_hold_sec, keyboard_device, mouse_device) |
| `vinput/` | protokół i nazwy klawiszy (wspólne dla serwera i klienta) + testy |
| `tools/client/` | klient konsolowy |
| `third_party/interception/` | Interception v1.0.1 (DLL, instalator, nagłówek, licencje) |
