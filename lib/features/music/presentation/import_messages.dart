/// Сообщения импорта и синхронизации для английского интерфейса телефона.
/// Сами они хранятся по-русски, как и на компьютере.
String importMessage(String text, {required bool russian}) {
  if (russian || !text.contains(RegExp('[А-Яа-яЁё]'))) return text;
  final parts = [
    for (final (pattern, english) in _messages)
      for (final match in RegExp(pattern).allMatches(text))
        english.replaceAllMapped(
          RegExp(r'\$(\d)'),
          (group) => match[int.parse(group[1]!)] ?? '',
        ),
  ];
  // Новое сообщение без перевода лучше показать общими словами.
  if (parts.isEmpty) return 'Something went wrong. Try again.';
  return parts
      .join(' ')
      .replaceAll('Любимые треки', 'Liked songs')
      .replaceAll('Моя музыка VK', 'My VK music');
}

const _messages = [
  // Импорт по ссылке и из CSV.
  (
    r'Новых онлайн-треков: (\d+)\. Плейлистов: (\d+)\. Пропущено: (\d+)',
    r'New online tracks: $1. Playlists: $2. Skipped: $3.',
  ),
  (
    r'Spotify: новых онлайн-треков (\d+), пропущено (\d+)',
    r'Spotify: new online tracks: $1, skipped: $2.',
  ),
  ('Читаем список треков', 'Reading the track list…'),
  ('CSV больше 16 МиБ', 'The CSV is larger than 16 MiB.'),
  ('CSV повреждён', 'The CSV is damaged: a quote is not closed.'),
  (
    'Нужен CSV из Exportify',
    'Use a CSV from Exportify with Track Name, Artist Name(s) and Track Duration (ms) columns.',
  ),
  ('В CSV нет треков', 'The CSV has no tracks.'),
  (
    'Источник не поддерживается|Вставьте корректную HTTPS|Нужна ссылка на .*Spotify',
    'Paste a link to a public Spotify playlist.',
  ),
  ('В плейлисте нет доступных треков', 'The playlist has no available tracks.'),
  (
    'Spotify не предоставил доступ',
    'Spotify did not give access to the playlist. Make sure it is public.',
  ),
  (
    'Изменился формат|Spotify изменил сайт',
    'Spotify has changed its site. Update Walone.',
  ),
  (
    'Spotify не вернул|Spotify вернул|ответ Spotify|адрес Spotify|перенаправлений Spotify',
    'Spotify did not return the playlist. Try again later.',
  ),
  // Синхронизация.
  ('Войдите в открывшемся окне', 'Sign in in the opened window…'),
  (r'Открываем (\w+)', r'Opening $1…'),
  ('Читаем плейлисты', 'Reading playlists…'),
  ('Проверяем «(.+)»', r'Checking “$1”…'),
  (r'Обновляем плейлисты (\w+)', r'Updating $1 playlists…'),
  ('Новых треков нет', 'No new tracks.'),
  (r'Добавлено: (\d+)', r'Tracks added: $1.'),
  (r'(\w+) не отдал: (.+)\.', r'$1 did not return: $2.'),
  ('Нажмите «Обновить»', 'Tap “Update” to add the tracks.'),
  ('Удаляем треки', 'Deleting tracks…'),
  (r'Удалено: (\d+)', r'Tracks deleted: $1.'),
  ('^Отменено', 'Canceled.'),
  ('Вход удалён', 'Signed out.'),
  (r'Вход в (\w+) завершился', r'The $1 session has ended. Sign in again.'),
  (
    'в стране, где он не работает',
    'Spotify thinks this phone is in a country where it is not available. '
        'Check that your VPN covers Walone, or switch the server.',
  ),
  ('Сейчас открыт VK', 'VK is in use right now. Try again later.'),
  ('Сейчас обновляется Spotify', 'Spotify is updating right now. Try again.'),
  (
    'Android System WebView',
    'Could not open the page. Update “Android System WebView” in Google Play.',
  ),
  (r'Окно (\w+) закрыто', r'The $1 window was closed.'),
  (r'(\w+) не ответил', r'$1 did not respond. Check your connection.'),
  (r'(\w+) просит подождать', r'$1 asks to wait. Try updating later.'),
  (r'Не удалось прочитать (\w+)', r'Could not read $1. Try again.'),
  (
    'Идёт другой импорт|Дождитесь окончания импорта',
    'Wait for the current import to finish and try again.',
  ),
  (r'Настройки (\w+) повреждены', r'$1 settings are damaged. Syncing is off.'),
  (r'Не удалось сохранить настройки (\w+)', r'Could not save $1 settings.'),
];
