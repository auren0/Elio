import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

class AppLocalizations {
  const AppLocalizations(this.locale);
  final Locale locale;
  static AppLocalizations of(BuildContext context) =>
      Localizations.of<AppLocalizations>(context, AppLocalizations) ??
      const AppLocalizations(Locale('en'));
  static const delegate = _Delegate();
  String text(String english) {
    if (locale.languageCode != 'ru') return english;
    final translated = _ru[english];
    if (translated != null) return translated;
    final bytes = RegExp(r'^(\d+) / (\d+) bytes$').firstMatch(english);
    if (bytes != null) return '${bytes[1]} / ${bytes[2]} байт';
    final progress = RegExp(r'^Imported (\d+) of (\d+) files$')
        .firstMatch(english);
    if (progress != null) {
      return 'Импортировано ${progress[1]} из ${progress[2]} файлов';
    }
    final completed = RegExp(r'^Imported (\d+) files to (.+)\.$')
        .firstMatch(english);
    if (completed != null) {
      return 'Импортировано файлов: ${completed[1]}. Папка: ${completed[2]}.';
    }
    final scan = RegExp(
      r'^(\d+) device folders or files became unavailable while scanning\. Reload to retry them\.$',
    ).firstMatch(english);
    if (scan != null) {
      return 'При сканировании стали недоступны файлы или папки: ${scan[1]}. Обновите список, чтобы повторить попытку.';
    }
    final pairing = RegExp(
      r'^Pairing mode enabled on port (\d+)\. Waiting for a request…$',
    ).firstMatch(english);
    if (pairing != null) {
      return 'Режим подключения включён на порту ${pairing[1]}. Ожидание запроса…';
    }
    final receiving = RegExp(r'^Receiving on port (\d+)\. Save location: (.+)$')
        .firstMatch(english);
    if (receiving != null) {
      return 'Приём на порту ${receiving[1]}. Папка сохранения: ${receiving[2]}';
    }
    final filterActive = RegExp(
      r'^Origin filter active: showing (\d+) of (\d+) \((\d+) hidden\)\.$',
    ).firstMatch(english);
    if (filterActive != null) {
      return 'Активен фильтр происхождения: показано ${filterActive[1]} из ${filterActive[2]} (скрыто: ${filterActive[3]}).';
    }
    final filterHidesAllIphone = RegExp(
      r'^Origin filter hides (?:all )?(\d+) items? in this tab\. Over iPhone USB, regular photos and videos in DCIM are listed under Unknown origin\.$',
    ).firstMatch(english);
    if (filterHidesAllIphone != null) {
      return 'Фильтр происхождения скрывает все файлы в этой вкладке (${filterHidesAllIphone[1]}). При подключении iPhone по USB обычные фото и видео из папки DCIM относятся к категории «Не удалось определить».';
    }
    final filterHidesAll = RegExp(
      r'^Origin filter hides (?:all )?(\d+) items? in this tab\.$',
    ).firstMatch(english);
    if (filterHidesAll != null) {
      return 'Фильтр происхождения скрывает все файлы в этой вкладке (${filterHidesAll[1]}).';
    }
    for (final entry in _prefixes.entries) {
      if (english.startsWith(entry.key)) {
        return entry.value +
            _translateDetails(english.substring(entry.key.length));
      }
    }
    return _translateDetails(english);
  }

  String _translateDetails(String value) {
    for (final entry in _details.entries) {
      value = value.replaceAll(entry.key, entry.value);
    }
    return value;
  }

  String count(int number, String one, String few, String many) {
    final formatted = _formatNumber(number);
    if (locale.languageCode != 'ru') {
      return '$formatted ${number == 1 ? one : many}';
    }
    final mod100 = number % 100, mod10 = number % 10;
    final word = mod100 >= 11 && mod100 <= 14
        ? many
        : mod10 == 1
        ? one
        : mod10 >= 2 && mod10 <= 4
        ? few
        : many;
    return '$formatted $word';
  }

  String _formatNumber(int number) {
    final digits = number.abs().toString();
    final separator = locale.languageCode == 'ru' ? '\u00A0' : ',';
    final buffer = StringBuffer(number < 0 ? '-' : '');
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buffer.write(separator);
      buffer.write(digits[i]);
    }
    return buffer.toString();
  }

  /// Translates a template and substitutes `{name}` placeholders with values.
  /// Values are inserted verbatim and are never themselves translated.
  String format(String english, [Map<String, String>? values]) {
    var result = text(english);
    if (values == null || values.isEmpty) return result;
    for (final entry in values.entries) {
      result = result.replaceAll('{${entry.key}}', entry.value);
    }
    return result;
  }
}

class _Delegate extends LocalizationsDelegate<AppLocalizations> {
  const _Delegate();
  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'ru' || locale.languageCode == 'en';
  @override
  Future<AppLocalizations> load(Locale locale) =>
      SynchronousFuture(AppLocalizations(locale));
  @override
  bool shouldReload(_Delegate old) => false;
}

extension ElioTranslation on BuildContext {
  String tr(String value) => AppLocalizations.of(this).text(value);
  String trf(String value, [Map<String, String>? args]) =>
      AppLocalizations.of(this).format(value, args);
}

const _prefixes = <String, String>{
  'Some previews could not be loaded: ':
      'Не удалось загрузить некоторые миниатюры: ',
  'Could not detect devices: ': 'Не удалось обнаружить устройства: ',
  'Could not read phone media: ': 'Не удалось прочитать медиа на телефоне: ',
  'Could not choose a folder: ': 'Не удалось выбрать папку: ',
  'Media scan stopped: ': 'Сканирование остановлено: ',
  'Import stopped: ': 'Импорт остановлен: ',
  'Pairing ended: ': 'Подключение завершено: ',
  'Error: ': 'Ошибка: ',
  'Saved: ': 'Сохранено: ',
  'Could not access iPhone media. Unlock it, tap Trust or Allow if prompted, and reconnect it. Check that Apple Devices is installed. ': 'Не удалось получить доступ к медиа на iPhone. Разблокируйте его, подтвердите доступ и подключите снова. Проверьте установку Apple Devices. ',
  'Could not refresh device status. Existing media remains available. ': 'Не удалось обновить состояние устройства. Загруженные файлы остаются доступны. ',
};

const _details = <String, String>{
  'FileSystemException:': 'Ошибка файловой системы:',
  'Could not load thumbnail': 'Не удалось загрузить миниатюру',
  'Windows error': 'Ошибка Windows',
  'Unlock the phone and allow file or photo access.':
      'Разблокируйте телефон и разрешите доступ к файлам или фото.',
  'path =': 'путь =',
};

const _ru = <String, String>{
  'Excluded edit sidecars': 'Исключено файлов правок',
  'Move is unavailable. This USB connection does not report delete support. Copy files and delete them on the phone.': 'Перемещение недоступно. Это подключение USB не сообщает о поддержке удаления. Скопируйте файлы и удалите их на телефоне.',
  'USB pipeline diagnostics': 'Диагностика обработки USB',
  'Counts at opening; discovery and previews may continue.': 'Количество на момент открытия; обнаружение и загрузка миниатюр могут продолжаться.',
  'USB objects enumerated': 'Перечислено объектов USB',
  'Container objects': 'Контейнеров',
  'Duplicate references': 'Повторных ссылок',
  'Excluded non-media or unsupported': 'Исключено немедиа или неподдерживаемых',
  'Unclassified objects': 'Нераспознанных объектов',
  'Metadata unavailable': 'Метаданные недоступны',
  'Unprocessed objects': 'Необработанных объектов',
  'Media accepted': 'Медиа принято',
  'Catalog media': 'Медиа в каталоге',
  'Move blocked: the computer sent no signature for "{name}". All originals are kept on the phone.':
      'Перемещение отклонено: компьютер не подписал квитанцию для «{name}». Все оригиналы остались на телефоне.',
  'Move blocked: the signature for "{name}" is not valid. Pair the devices again. All originals are kept on the phone.':
      'Перемещение отклонено: подпись квитанции для «{name}» недействительна. Выполните сопряжение заново. Все оригиналы остались на телефоне.',
  'Move blocked: the receipt from the computer does not match the sent file "{name}". All originals are kept on the phone.':
      'Перемещение отклонено: квитанция компьютера не совпадает с отправленным файлом «{name}». Все оригиналы остались на телефоне.',
  'Move blocked: the receipt for "{name}" is expired or invalid. All originals are kept on the phone.':
      'Перемещение отклонено: квитанция для «{name}» просрочена или некорректна. Все оригиналы остались на телефоне.',
  'Move is limited to {max} files; {count} are selected. Nothing was copied or removed.':
      'Переместить можно не больше {max} файлов за раз, выбрано: {count}. Ничего не копировалось и не удалялось.',
  'Move cancelled: copy transfer did not complete. All originals are kept on the phone. {error}':
      'Перемещение отменено: копирование не завершено. Все оригиналы остались на телефоне. {error}',
  'Show': 'Показать',
  'Hide': 'Скрыть',
  'Service files hidden: {count}': 'Скрыто служебных файлов: {count}',
  'Service files shown: {count}': 'Показаны служебные файлы: {count}',
  'Folders protected by Android: {count}': 'Папки под защитой Android: {count}',
  'Visible after filters': 'Видно после фильтров',
  'Thumbnails loaded (session)': 'Миниатюр загружено (сеанс)',
  'Thumbnails unavailable': 'Миниатюры недоступны',
  'No preview': 'Нет превью',
  'Thumbnail errors': 'Ошибок миниатюр',
  'Catalog counts do not match discovery. Retry the scan.': 'Количество файлов в каталоге не совпадает с результатом обнаружения. Повторите сканирование.',
  'Some iPhone screenshots cannot be identified over USB. Recognition uses explicit names, folders and supported embedded capture metadata. Other images remain in Photos and All.': 'Некоторые снимки экрана iPhone невозможно распознать по USB. Распознавание использует явные имена файлов и папок и поддерживаемые встроенные метаданные снимка. Остальные изображения остаются во вкладках «Фото» и «Все».',
  'Embedded metadata checked': 'Встроенные метаданные проверены',
  'Metadata-marked screenshots': 'Снимков экрана с метками в метаданных',
  'Scanning media…': 'Сканирование медиа…',
  'Scan completed.': 'Сканирование завершено.',
  'Scan incomplete — some folders or objects could not be read.': 'Сканирование неполное — некоторые папки или объекты не удалось прочитать.',
  'Scan failed — retry available.':
      'Ошибка сканирования — можно повторить попытку.',
  'Scan cancelled — results may be incomplete.':
      'Сканирование отменено — результаты могут быть неполными.',
  'Media discovered': 'Обнаружено медиафайлов',
  'Folders visited': 'Папок просмотрено',
  'Enumeration errors': 'Ошибок перечисления',
  'Last enumeration error': 'Последняя ошибка перечисления',
  'Stop scan': 'Остановить сканирование',
  'Show in folder': 'Показать в папке',
  'Media actions': 'Действия с файлом',
  'Source folder unavailable': 'Папка источника недоступна',
  'Located in this folder': 'Файл находится в этой папке',
  'Media origin filters': 'Фильтры происхождения',
  'Captured with phone camera': 'Снято камерой телефона',
  'Downloaded media': 'Скачанные файлы',
  'Screenshots and screen recordings': 'Скриншоты и записи экрана',
  'Unknown origin': 'Не удалось определить',
  'Reset filters': 'Сбросить фильтры',
  'Done': 'Готово',
  'No media matches the selected filters.':
      'Нет файлов, соответствующих выбранным фильтрам.',
  'Origin filter active.': 'Активен фильтр происхождения.',
  'Over iPhone USB, regular photos and videos in DCIM are listed under Unknown origin.': 'При подключении iPhone по USB обычные фото и видео из папки DCIM относятся к категории «Не удалось определить».',
  'Collapse scan details': 'Свернуть сведения о сканировании',
  'Expand scan details': 'Развернуть сведения о сканировании',
  'Grid density': 'Размер миниатюр',
  'Comfortable grid': 'Обычная сетка',
  'Compact grid': 'Компактная сетка',
  'Dense grid': 'Плотная сетка',
  'Monochrome': 'Монохромный',
  'Copy selected files?': 'Скопировать выбранные файлы?',
  'Selected files include items hidden by the current view':
      'Среди выбранных файлов есть скрытые в текущем представлении',
  'All selected files will be copied.':
      'Будут скопированы все выбранные файлы.',
  'Transfer details': 'Подробности передачи',
  'More actions': 'Другие действия',
  'Close': 'Закрыть',
  'Could not decode this HEIC photo. Check that Windows HEIF Image Extensions and HEVC Video Extensions are installed, and that the file is not damaged.': 'Не удалось декодировать фото HEIC. Проверьте, установлены ли расширения Windows HEIF и HEVC и не повреждён ли файл.',
  'Open HEIC in an external app': 'Открывать HEIC во внешнем приложении',
  "Open HEIC and HEIF files using the default Windows app instead of Elio's built-in viewer.": 'Открывать HEIC и HEIF через приложение Windows по умолчанию вместо просмотрщика Elio.',
  'Opening HEIC in an external app…': 'Открытие HEIC во внешнем приложении…',
  'Preparing HEIC file…': 'Подготовка файла HEIC…',
  'Windows could not open this HEIC file. Install or select a compatible viewer and make sure the HEIF/HEVC codec is available.': 'Windows не удалось открыть этот файл HEIC. Установите или выберите совместимое приложение и убедитесь, что доступен кодек HEIF/HEVC.',
  'The phone could not provide this HEIC file. Check the USB connection and try again.': 'Не удалось получить файл HEIC с телефона. Проверьте подключение USB и повторите попытку.',
  'Not enough free disk space to prepare this HEIC file.':
      'Недостаточно свободного места на диске для подготовки файла HEIC.',
  'The HEIC file is larger than the temporary staging limit.':
      'Файл HEIC превышает лимит временного хранения.',
  'The phone returned an incomplete HEIC file.':
      'Телефон вернул неполный файл HEIC.',
  'The external application could not be started.':
      'Не удалось запустить внешнее приложение.',
  'Could not prepare the HEIC file.': 'Не удалось подготовить файл HEIC.',
  'Could not open the HEIC file': 'Не удалось открыть файл HEIC',
  'Start playback automatically when opening a video.':
      'Начинать воспроизведение сразу после открытия видео.',
  'Move is unavailable for this device. You can copy files to the computer and keep the originals on your phone.': 'Перемещение пока недоступно для этого устройства. Вы можете скопировать файлы на компьютер, сохранив оригиналы на телефоне.',
  'Choose folder': 'Выбрать папку',
  'Change folder': 'Изменить папку',
  'Choose a destination folder before copying.':
      'Выберите папку назначения перед копированием.',
  'Select at least one file to copy.':
      'Выберите хотя бы один файл для копирования.',
  'A copy is already in progress.': 'Копирование уже выполняется.',
  'Connect a phone to copy files.':
      'Подключите телефон для копирования файлов.',
  'Move is unavailable. This device does not allow deleting originals over USB. Copy files and delete them on the phone.': 'Перемещение недоступно. Это устройство не разрешает удалять оригиналы по USB. Скопируйте файлы и удалите их на телефоне.',
  'Move is unavailable. This device reports delete support, but Elio has not verified safe source deletion. Copy files and delete them on the phone.': 'Перемещение недоступно. Устройство сообщает о поддержке удаления, но Elio не проверил безопасное удаление источников. Скопируйте файлы и удалите их на телефоне.',
  'Move is unavailable. Safe source deletion has not been verified for this device. Copy files and delete them on the phone.': 'Перемещение недоступно. Безопасное удаление источников для этого устройства не проверено. Скопируйте файлы и удалите их на телефоне.',
  'Copy history': 'История копирования',
  'No copies have been recorded yet.': 'Копирования ещё не записаны.',
  'Unknown device': 'Неизвестное устройство',
  'Show copied originals on device': 'Показать скопированные на телефоне',
  'Connect the phone to show copied originals.':
      'Подключите телефон, чтобы показать скопированные оригиналы.',
  'No verified copies are recorded for this device.':
      'Для этого устройства нет записей о проверенных копиях.',
  'The copied originals are not available in the current device view.':
      'Скопированные оригиналы недоступны в текущем представлении устройства.',
  'Showing copied originals on this device. Verified copies are highlighted.': 'Показаны скопированные оригиналы на этом устройстве. Проверенные копии выделены.',
  'Copied originals remain on the iPhone. Delete them in Photos on the iPhone when you no longer need them. Elio does not delete originals over USB.': 'Скопированные оригиналы остаются на iPhone. Удалите их в приложении «Фото» на iPhone, когда они больше не нужны. Elio не удаляет оригиналы по USB.',
  'Copied originals remain on the phone. Elio does not delete originals over USB. Remove them on the phone when you no longer need them.': 'Скопированные оригиналы остаются на телефоне. Elio не удаляет оригиналы по USB. Удалите их на телефоне, когда они больше не нужны.',
  'Connected via USB': 'Подключено по USB',
  'Media scan complete': 'Сканирование медиа завершено',
  'Overall progress': 'Общий прогресс',
  'Current file': 'Текущий файл',
  'Files completed': 'Завершено файлов',
  'Copied': 'Скопировано',
  'Source verified': 'Источник проверен',
  'Copied without source verification': 'Скопировано без проверки источника',
  'Failed': 'Ошибки',
  'Destination': 'Папка назначения',
  'Unavailable': 'Недоступно',
  'Calculating remaining time…': 'Расчёт оставшегося времени…',
  'Less than a minute remaining': 'Осталось меньше минуты',
  'Estimated time remaining': 'Примерно осталось',
  'min': 'мин',
  'sec': 'сек',
  's': 'с',
  'Autoplay videos': 'Автоматически воспроизводить видео',
  'Fit to window': 'По размеру окна',
  'Copy': 'Копировать',
  'Move': 'Переместить',
  'Copying': 'Копирование',
  'Move is unavailable because Elio cannot safely delete originals over USB yet.': 'Перемещение недоступно: Elio пока не умеет безопасно удалять оригиналы по USB.',
  'Copied and verified': 'Скопировано и проверено',
  'Copied; source could not be rechecked':
      'Скопировано; повторно проверить источник не удалось',
  'Copy failed': 'Не удалось скопировать',
  'Not enough destination space': 'Недостаточно места в папке назначения',
  'Access denied': 'Доступ запрещён',
  'Verification failed': 'Проверка не пройдена',
  'Skipped': 'Пропущено',
  'Copy finished. See results below.':
      'Копирование завершено. Результаты приведены ниже.',
  'Copy cancelled. Completed copies were kept.':
      'Копирование отменено. Завершённые копии сохранены.',
  'Some previews could not be loaded.':
      'Не удалось загрузить некоторые миниатюры.',
  'bytes': 'байт',
  'Choose where received files will be saved':
      'Выберите папку для полученных файлов',
  'Could not detect devices.': 'Не удалось обнаружить устройства.',
  'Could not refresh device status. Existing media remains available.': 'Не удалось обновить состояние устройства. Загруженные файлы остаются доступны.',
  'Could not read phone media. Unlock the phone and allow access.': 'Не удалось прочитать медиа на телефоне. Разблокируйте телефон и разрешите доступ.',
  'Media scan stopped. Some items may be missing.':
      'Сканирование остановлено. Некоторые файлы могут отсутствовать.',
  'Could not choose a folder.': 'Не удалось выбрать папку.',
  'Import stopped. Files already completed were kept.':
      'Импорт остановлен. Завершённые файлы сохранены.',
  'Could not access iPhone media. Unlock it, tap Trust or Allow if prompted, and reconnect it. Check that Apple Devices is installed.': 'Не удалось получить доступ к медиа на iPhone. Разблокируйте его, подтвердите доступ и подключите снова. Проверьте установку Apple Devices.',
  'Transfer cancelled.': 'Передача отменена.',
  'Transfer declined.': 'Передача отклонена.',
  'Connection failed. Check the connection and try again.':
      'Не удалось подключиться. Проверьте соединение и повторите попытку.',
  'Could not access the file or folder. Check permissions and try again.': 'Не удалось открыть файл или папку. Проверьте разрешения и повторите попытку.',
  'Transfer failed. Check the settings and try again.':
      'Передача не удалась. Проверьте настройки и повторите попытку.',
  'Pairing failed. Check the connection and try again.': 'Не удалось подключить устройства. Проверьте соединение и повторите попытку.',
  'Import': 'Импорт',
  'Nearby': 'Рядом',
  'Media': 'Медиа',
  'Settings': 'Настройки',
  'Appearance': 'Оформление',
  'System': 'Системная',
  'Light': 'Светлая',
  'Dark': 'Тёмная',
  'Language': 'Язык',
  'Accent color': 'Акцентный цвет',
  'Font': 'Шрифт',
  'About Elio': 'О Elio',
  'Early development build': 'Ранняя версия приложения',
  'Green': 'Зелёный',
  'Blue': 'Синий',
  'Purple': 'Фиолетовый',
  'Orange': 'Оранжевый',
  'Import from phone': 'Импорт с телефона',
  'Refresh devices': 'Обновить устройства',
  'Change device': 'Выбрать другое устройство',
  'Reload media': 'Обновить медиа',
  'All': 'Все',
  'Photos': 'Фото',
  'Screenshots': 'Снимки экрана',
  'Videos': 'Видео',
  'Folders': 'Папки',
  'Select all': 'Выбрать все',
  'Select item': 'Выбрать элемент',
  'Deselect item': 'Снять выбор с элемента',
  'Clear selection': 'Снять выделение',
  'Choose destination': 'Выбрать папку',
  'Change destination': 'Изменить папку',
  'Cancel': 'Отмена',
  'Back to parent folder': 'В родительскую папку',
  'Date unavailable': 'Дата неизвестна',
  'Content date': 'Дата содержимого',
  'File created': 'Файл создан',
  'File modified': 'Файл изменён',
  'Previous': 'Назад',
  'Next': 'Вперёд',
  'Fullscreen': 'На весь экран',
  'Exit fullscreen': 'Выйти из полноэкранного режима',
  'Zoom in': 'Увеличить',
  'Zoom out': 'Уменьшить',
  'Play': 'Воспроизвести',
  'Pause': 'Пауза',
  'Mute': 'Выключить звук',
  'Pairing is not running on the computer. On the computer open Elio and press Start pairing, check that both devices are on the same Wi-Fi and that the address is correct, then try again.': 'Сопряжение на ПК не запущено. На компьютере откройте Elio и нажмите «Начать сопряжение», проверьте, что оба устройства в одной сети Wi-Fi и адрес указан верно, затем повторите.',
  'The computer closed the connection before the transfer started (it was busy or restarted receiving). Nothing was copied; the originals were not touched. Try again.': 'Компьютер закрыл соединение до начала передачи (он был занят или перезапустил приём). Ничего не скопировано, оригиналы не затронуты. Повторите.',
  'The computer closed the connection before approving the file. Nothing was copied; the originals were not touched. Try again.': 'Компьютер закрыл соединение, не подтвердив файл. Ничего не скопировано, оригиналы не затронуты. Повторите.',
  'The computer closed the connection before confirming the copy, so it is not verified. The original was not touched and Move did not run. Try again.': 'Компьютер закрыл соединение, не подтвердив копию, поэтому она не проверена. Оригинал не затронут, Move не выполнялся. Повторите.',
  'The computer closed the connection before sending the Move receipt, so the copy is not verified. The original was not touched and Move did not run. Try again.': 'Компьютер закрыл соединение, не прислав квитанцию Move, поэтому копия не проверена. Оригинал не затронут, Move не выполнялся. Повторите.',
  'the computer': 'компьютер',
  'Move {count} originals to the computer?': 'Переместить оригиналы на компьютер ({count})?',
  'Elio copies {count} file(s) to {computer} and checks every copy (SHA-256).': 'Elio скопирует файлы ({count}) на {computer} и проверит каждую копию (SHA-256).',
  'Right before Android asks you, the computer checks the copies again and locks them so they cannot change.': 'Прямо перед запросом Android компьютер ещё раз проверит копии и заблокирует их, чтобы они не изменились.',
  'Android then shows its own dialog. If you allow it, the originals go to the Android Trash, where they can be restored for 30 days. Nothing is deleted permanently.': 'Затем Android покажет свой диалог. Если вы разрешите, оригиналы попадут в корзину Android, откуда их можно восстановить в течение 30 дней. Ничего не удаляется безвозвратно.',
  'If anything fails, all originals stay on the phone.': 'При любой ошибке все оригиналы остаются на телефоне.',
  'Move to computer ({count})': 'Переместить на компьютер ({count})',
  'Move sends originals to the Android Trash only after the computer has verified and locked the copies.': 'Move отправляет оригиналы в корзину Android только после того, как компьютер проверил и заблокировал копии.',
  'The computer is re-checking the copies…': 'Компьютер перепроверяет копии…',
  'Move stopped: {error}. Check the gallery and the Android Trash before trying again.': 'Move остановлен: {error}. Проверьте галерею и корзину Android перед повтором.',
  'Move stopped: "{name}" is no longer on the computer. All originals are kept on the phone.': 'Move остановлен: «{name}» больше нет на компьютере. Все оригиналы остались на телефоне.',
  'Move stopped: "{name}" was changed on the computer after copying. All originals are kept on the phone.': 'Move остановлен: «{name}» изменён на компьютере после копирования. Все оригиналы остались на телефоне.',
  'Move stopped: the computer cannot open "{name}" (another program may be using it). All originals are kept on the phone.': 'Move остановлен: компьютер не может открыть «{name}» (возможно, файл занят другой программой). Все оригиналы остались на телефоне.',
  'Move stopped: the computer no longer knows the copy of "{name}" (receiving was restarted). Copy again; all originals are kept on the phone.': 'Move остановлен: компьютер больше не знает копию «{name}» (приём был перезапущен). Скопируйте заново; все оригиналы остались на телефоне.',
  'Move stopped: the computer could not re-check "{name}" (not reachable, or Elio on the computer is outdated). All originals are kept on the phone.': 'Move остановлен: компьютер не смог перепроверить «{name}» (недоступен или на компьютере устаревший Elio). Все оригиналы остались на телефоне.',
  'The Move journal was unreadable and was kept as {path}. Check the gallery and the Android Trash.': 'Журнал Move не читался и сохранён как {path}. Проверьте галерею и корзину Android.',
  'An interrupted Move was checked: {trashed} in the Android Trash, {retained} still on the phone, {uncertain} unclear. Nothing was deleted automatically.': 'Проверен прерванный Move: в корзине Android — {trashed}, на телефоне — {retained}, неясно — {uncertain}. Ничего не удалялось автоматически.',
  'Could not check an interrupted Move: {error}': 'Не удалось проверить прерванный Move: {error}',
  'Move is not available for iPhone. Use Copy; the originals stay on the iPhone.': 'Move недоступен для iPhone. Используйте копирование; оригиналы остаются на iPhone.',
  'Checking that the receiver is running…': 'Проверяю, запущен ли приём на компьютере…',
  'The receiver is not running. On the computer open Elio and start receiving, check that both devices are on the same Wi-Fi and that the firewall allows Elio, then try again. Nothing was copied; the originals were not touched.': 'Приёмник не запущен. На компьютере откройте Elio и запустите приём, проверьте, что оба устройства в одной сети Wi-Fi и брандмауэр разрешает Elio, и повторите. Ничего не скопировано, оригиналы не затронуты.',
  'Volume': 'Громкость',
  'Unmute': 'Включить звук',
  'Nearby devices': 'Устройства рядом',
  'Discovery is not available yet': 'Поиск устройств пока недоступен',
  'Your moments,\ncloser together.': 'Ваши моменты\nстанут ближе.',
  'A quiet place for your photos and videos to move between devices.':
      'Удобное место для передачи фотографий и видео между устройствами.',
  'Pair devices using an IP address, then send and receive files securely.':
      'Подключите устройства по IP-адресу для безопасной передачи файлов.',
  'Pair devices': 'Подключить устройства',
  'Receive files': 'Принять файлы',
  'Recent transfers': 'Недавние передачи',
  'Your completed transfers will appear here.':
      'Завершённые передачи появятся здесь.',
  'Retry': 'Повторить',
  'Secure transfer': 'Защищённая передача',
  'Decline': 'Отклонить',
  'Accept': 'Принять',
  'Send file': 'Отправить файл',
  'Cancel transfer': 'Отменить передачу',
  'Connect': 'Подключить',
  'Enable pairing mode': 'Включить режим подключения',
  'Cancel pairing': 'Отменить подключение',
  'Confirm pairing request': 'Подтвердите подключение',
  'Codes match': 'Коды совпадают',
  'Device disconnected.': 'Устройство отключено.',
  'Importing…': 'Импорт…',
  'No media selected.': 'Медиа не выбраны.',
  'Import cancelled. Files already completed were kept.':
      'Импорт отменён. Завершённые файлы сохранены.',
  'Some previews could not be decoded.':
      'Не удалось декодировать некоторые миниатюры.',
  'Choose where to import photos and videos':
      'Выберите папку для импорта фото и видео',
  'Clear': 'Очистить',
  'Send': 'Отправить',
  'Remove': 'Удалить',
  'No accessible media folders here.': 'Здесь нет доступных папок с медиа.',
  'No media in this category.': 'В этой категории нет медиа.',
  'USB import is not available on this platform yet. Wi-Fi transfer remains available under Nearby.': 'Импорт по USB пока недоступен на этой платформе. Передача по Wi-Fi доступна в разделе «Рядом».',
  'Connect your phone with a USB cable': 'Подключите телефон по USB',
  'Choose a connected device': 'Выберите подключённое устройство',
  'Looking for devices': 'Поиск устройств',
  'No accessible device found': 'Доступные устройства не найдены',
  'Device detected': 'Устройство обнаружено',
  'Waiting for phone access': 'Ожидание доступа к телефону',
  'Connected and ready': 'Подключено и готово',
  'Device disconnected': 'Устройство отключено',
  'Connection error': 'Ошибка подключения',
  'Your phone is not accessible yet. Check the unlock state and USB permissions.':
      'Телефон пока недоступен. Проверьте разблокировку и разрешения USB.',
  'Connect your phone to the computer using USB.':
      'Подключите телефон к компьютеру через USB.',
  'Unlock your phone.': 'Разблокируйте телефон.',
  'Open the USB settings on your phone.': 'Откройте настройки USB на телефоне.',
  'Select File transfer.': 'Выберите «Передача файлов».',
  'Connect your iPhone to the computer using USB.':
      'Подключите iPhone к компьютеру через USB.',
  'Unlock your iPhone.': 'Разблокируйте iPhone.',
  'If prompted, tap Trust or allow photo access.': 'Если появится запрос, нажмите «Доверять» или разрешите доступ к фотографиям.',
  'Wait for your iPhone to appear in Elio.':
      'Дождитесь появления iPhone в Elio.',
  'The USB mode is selected on the phone itself. Elio cannot switch Android to file transfer automatically.': 'Режим USB выбирается на самом телефоне. Elio не может автоматически переключить Android в режим передачи файлов.',
  'The exact prompt depends on the iPhone and iOS version.':
      'Точный запрос зависит от модели iPhone и версии iOS.',
  'If Windows cannot find the iPhone, install the Apple Devices app and reconnect it.': 'Если Windows не видит iPhone, установите приложение Apple Devices и подключите iPhone снова.',
  'The exact prompt depends on the iPhone and iOS version. If Windows cannot find the iPhone, install the Apple Devices app and reconnect it.': 'Точный запрос зависит от модели iPhone и версии iOS. Если Windows не видит iPhone, установите приложение Apple Devices и подключите iPhone снова.',
  'Unlock your phone. On Android, choose File Transfer. On iPhone, tap Trust or Allow if prompted. If Windows cannot find the iPhone, install the Apple Devices app and reconnect it.': 'Разблокируйте телефон. На Android выберите передачу файлов. На iPhone подтвердите доверие или разрешите доступ. Если Windows не видит iPhone, установите Apple Devices и подключите его снова.',
  'Portable device': 'Портативное устройство',
  'USB device': 'USB-устройство',
  'Only media exposed over USB is shown. The iPhone may convert files; choose Keep Originals in Settings > Apps > Photos to prevent conversion. Download iCloud originals to the phone first.': 'Показаны только файлы, доступные по USB. iPhone может преобразовывать файлы; для сохранения оригиналов измените настройки приложения «Фото». Сначала загрузите оригиналы из iCloud на телефон.',
  'No accessible media. Unlock the iPhone, tap Trust or Allow if prompted, and reload. If it remains unavailable, reconnect it and check that Apple Devices is installed.': 'Нет доступных медиафайлов. Разблокируйте iPhone, подтвердите доступ и обновите список. Если это не помогло, переподключите телефон и проверьте установку Apple Devices.',
  'No accessible photos or videos. Unlock the phone and allow photo access or select File Transfer, then reload.': 'Нет доступных фото или видео. Разблокируйте телефон, разрешите доступ или выберите передачу файлов и обновите список.',
  'Selected media': 'Выбранные медиа',
  'Grouped by capture date when it is available in the file. Selection is temporary.': 'Файлы сгруппированы по дате съёмки, если она доступна. Выбор сохраняется временно.',
  'Reading files…': 'Чтение файлов…',
  'Choose photos and videos': 'Выбрать фото и видео',
  'Date unknown': 'Дата неизвестна',
  'Could not open the selected files. Please try again.':
      'Не удалось открыть выбранные файлы. Попробуйте ещё раз.',
  'Enable pairing on the receiving device, then connect from the other device.': 'Включите подключение на принимающем устройстве, затем подключитесь с другого устройства.',
  'On the receiving device, enable pairing mode. On the other device, enter its IP address and connect.': 'Включите режим подключения на принимающем устройстве. На другом устройстве введите его IP-адрес и подключитесь.',
  'Receiving device IP address': 'IP-адрес принимающего устройства',
  'Enter a valid IP address.': 'Введите правильный IP-адрес.',
  'Starting pairing mode…': 'Включение режима подключения…',
  'Connecting…': 'Подключение…',
  'Device paired successfully.': 'Устройства подключены.',
  'Pairing cancelled.': 'Подключение отменено.',
  'Paired device': 'Подключённое устройство',
  'Manual credentials': 'Ручные сертификаты',
  'For manual setup, import your certificate, private key and the peer CA. Verify the peer fingerprint using a trusted channel. Paired devices use saved credentials automatically.': 'Для ручной настройки импортируйте сертификат, закрытый ключ и сертификат другого устройства. Проверьте отпечаток по доверенному каналу. Подключённые устройства используют сохранённые данные автоматически.',
  'Import certificate': 'Импортировать сертификат',
  'Certificate loaded': 'Сертификат загружен',
  'Import private key': 'Импортировать закрытый ключ',
  'Private key loaded': 'Закрытый ключ загружен',
  'Import peer CA': 'Импортировать сертификат другого устройства',
  'Peer CA loaded': 'Сертификат другого устройства загружен',
  'Verified peer certificate SHA-256 fingerprint':
      'Проверенный отпечаток SHA-256 сертификата',
  'Port': 'Порт',
  'Receiver IP address': 'IP-адрес получателя',
  'Enable receiving': 'Включить приём',
  'Stop receiving': 'Остановить приём',
  'Cancel current transfer': 'Отменить текущую передачу',
  'Accept incoming file?': 'Принять входящий файл?',
  'Pair devices to start a secure transfer.':
      'Подключите устройства для безопасной передачи.',
  'Starting receiver…': 'Запуск приёма…',
  'Connecting and waiting for approval…':
      'Подключение и ожидание подтверждения…',
  'Transfer complete.': 'Передача завершена.',
  'Receiving stopped.': 'Приём остановлен.',
  'Could not open media': 'Не удалось открыть медиа',
  'Copy cancelled. USB cleanup was incomplete. If media cannot be read, unlock or reconnect the phone, then refresh.': 'Копирование отменено. Очистка USB не завершена. Если файлы недоступны, разблокируйте или переподключите телефон и обновите список.',
  'Original unavailable over USB. Unlock the phone and check that the original is downloaded, then try again.': 'Оригинал недоступен по USB. Разблокируйте телефон, убедитесь, что оригинал загружен, и повторите попытку.',
  'Could not decode photo': 'Не удалось декодировать фото',
  'Loading from phone': 'Загрузка с телефона',
  'Could not change fullscreen': 'Не удалось изменить полноэкранный режим',
  'Compare this code with the other device:':
      'Сравните этот код с кодом на другом устройстве:',
  'Only confirm if the codes match.':
      'Подтверждайте только если коды совпадают.',
  'Could not access this device’s secure identity.':
      'Не удалось получить защищённые данные этого устройства.',
  'Check secure storage and try again. Existing credentials were not replaced.': 'Проверьте защищённое хранилище и попробуйте снова. Сохранённые данные не были заменены.',
  'Selected': 'Выбрано',
  'Save location': 'Папка сохранения',
  'Android companion copy': 'Копирование с Android',
  'Read-only transfer. Move to Trash is unavailable.':
      'Передача только для чтения. Перемещение в корзину недоступно.',
  'Pairing and receiving use different ports. Pair first; the receiver can then accept files while it is running.': 'Сопряжение и приём используют разные порты. Сначала выполните сопряжение; затем приёмник сможет принимать файлы, пока он запущен.',
  'Both devices must be on the same local network. If the phone cannot connect, allow Elio on Private networks in Windows Firewall; do not disable the firewall.': 'Оба устройства должны находиться в одной локальной сети. Если телефон не подключается, разрешите Elio для частных сетей в брандмауэре Windows; не отключайте брандмауэр.',
  '1. Desktop network address': '1. Сетевой адрес компьютера',
  'Choose the address that belongs to your home Ethernet or Wi-Fi network. VPN and virtual interfaces are marked.': 'Выберите адрес домашней сети Ethernet или Wi-Fi. VPN и виртуальные интерфейсы помечены.',
  'Refresh addresses': 'Обновить адреса',
  'No local IPv4 address was found. Connect to the local network and refresh.': 'Локальный IPv4-адрес не найден. Подключитесь к локальной сети и обновите список.',
  'VPN or virtual interface': 'VPN или виртуальный интерфейс',
  'Home LAN address': 'Адрес домашней сети',
  '2. Pair the phone': '2. Сопряжение с телефоном',
  'Pairing uses port 49328 only while pairing is running.':
      'Сопряжение использует порт 49328 только во время работы.',
  'Start pairing': 'Начать сопряжение',
  'Stop pairing': 'Остановить сопряжение',
  'Pairing is stopped.': 'Сопряжение остановлено.',
  'Starting pairing…': 'Запуск сопряжения…',
  'Stopping pairing…': 'Остановка сопряжения…',
  'Pairing is listening on {address}:{port}. On the phone, enter this address and connect. Waiting for a request…': 'Сопряжение ожидает на {address}:{port}. На телефоне укажите этот адрес и подключитесь. Ожидание запроса…',
  'Pairing failed: {error}': 'Ошибка сопряжения: {error}',
  'Pairing expired. Start pairing again.':
      'Время сопряжения истекло. Запустите сопряжение снова.',
  'Pairing succeeded. Start the receiver when you are ready.':
      'Сопряжение выполнено. Запустите приёмник, когда будете готовы.',
  'Paired devices': 'Сопряжённые устройства',
  'No paired devices yet. Start pairing, then enter the address above on the phone.': 'Сопряжённых устройств пока нет. Запустите сопряжение и укажите адрес выше на телефоне.',
  'Select the paired phone': 'Выберите сопряжённый телефон',
  'Peer certificate SHA-256': 'Отпечаток сертификата телефона SHA-256',
  'This device certificate SHA-256':
      'Отпечаток сертификата этого компьютера SHA-256',
  '3. Receiver': '3. Приёмник',
  'The receiver listens on port 49329 until you stop it. It requires a paired phone and an approved destination folder.': 'Приёмник ожидает на порту 49329, пока вы его не остановите. Нужны сопряжённый телефон и выбранная папка назначения.',
  'Destination folder': 'Папка назначения',
  'Choose destination folder': 'Выбрать папку назначения',
  'No destination folder selected.': 'Папка назначения не выбрана.',
  'Destination is unavailable.': 'Папка назначения недоступна.',
  'Start read-only receiver': 'Запустить приёмник (только чтение)',
  'Stop receiver': 'Остановить приёмник',
  'Receiver is stopped.': 'Приёмник остановлен.',
  'Stopping receiver…': 'Остановка приёмника…',
  'Receiver is listening on {address}:{port}.':
      'Приёмник ожидает на {address}:{port}.',
  'Receiver failed: {error}': 'Ошибка приёмника: {error}',
  'Could not start the receiver: {error}':
      'Не удалось запустить приёмник: {error}',
  'Port {port} is already in use. Stop the other program or choose another port.': 'Порт {port} уже используется. Остановите другую программу или выберите другой порт.',
  'The selected address {address} is not available. Choose another network address.':
      'Выбранный адрес {address} недоступен. Выберите другой сетевой адрес.',
  'Certificate SHA-256 fingerprint': 'Отпечаток сертификата SHA-256',
  'Copy fingerprint': 'Копировать отпечаток',
  'Fingerprint copied.': 'Отпечаток скопирован.',
  'Copy address': 'Копировать адрес',
  'Address copied.': 'Адрес скопирован.',
  'Certificate could not be loaded: {error}':
      'Не удалось загрузить сертификат: {error}',
  'Pair with the phone first.': 'Сначала выполните сопряжение с телефоном.',
  'Desktop address': 'Адрес компьютера',
  'Enter the desktop IPv4 address shown on the desktop.':
      'Введите IPv4-адрес компьютера, показанный на компьютере.',
  'Companion port (default 49329)': 'Порт приёмника (по умолчанию 49329)',
  'Select phone originals': 'Выбрать оригиналы на телефоне',
  'Copy selected originals': 'Скопировать выбранные оригиналы',
  'Copy selected Android originals':
      'Скопировать выбранные оригиналы с Android',
  'Receive selected Android originals': 'Принять выбранные оригиналы с Android',
  'No originals selected.': 'Оригиналы не выбраны.',
  'Select originals on this phone first':
      'Сначала выберите оригиналы на телефоне',
  'Reading selected originals…': 'Чтение выбранных оригиналов…',
  'Sending {name} ({current}/{total})…': 'Отправка {name} ({current}/{total})…',
  'Selected {count} original(s). No media was changed.':
      'Выбрано оригиналов: {count}. Медиафайлы не изменялись.',
  'All selected originals copied and receiver verified; phone originals retained.': 'Все выбранные оригиналы скопированы и проверены приёмником; оригиналы на телефоне сохранены.',
  '{verified}/{total} receiver-verified copies. Remaining items were not completed; phone originals retained. {error}': 'Проверено приёмником: {verified}/{total}. Остальные элементы не завершены; оригиналы на телефоне сохранены. {error}',
  'Verified copy: {name}. SHA-256: {hash}. Phone original retained.': 'Проверенная копия: {name}. SHA-256: {hash}. Оригинал на телефоне сохранён.',
  'Verified copy saved: {path}. SHA-256: {hash}. Phone original retained.': 'Проверенная копия сохранена: {path}. SHA-256: {hash}. Оригинал на телефоне сохранён.',
  'Verified copy: {name}. File SHA-256: {hash}. Phone original retained.': 'Проверенная копия: {name}. SHA-256 файла: {hash}. Оригинал на телефоне сохранён.',
  'Verified copy saved: {path}. File SHA-256: {hash}. Phone original retained.': 'Проверенная копия сохранена: {path}. SHA-256 файла: {hash}. Оригинал на телефоне сохранён.',
  'Unverified: {name}. {error}': 'Не проверено: {name}. {error}',
  'Accept selected Android original?': 'Принять выбранный оригинал с Android?',
  'Save in {destination}?': 'Сохранить в {destination}?',
  'Accept copy': 'Принять копию',
  'Transfer declined; original retained.':
      'Передача отклонена; оригинал сохранён.',
  'Transfer cancelled; original retained.':
      'Передача отменена; оригинал сохранён.',
  'Secure connection check failed. Pair both devices again and retry; the original is retained.': 'Проверка защищённого соединения не удалась. Сопрягите устройства заново и повторите; оригинал сохранён.',
  'Could not reach the other device. Check the IP address, port, Wi-Fi network and firewall; the original is retained.': 'Не удалось связаться с другим устройством. Проверьте IP-адрес, порт, сеть Wi-Fi и брандмауэр; оригинал сохранён.',
  'The connection timed out. Check the network and retry; the original is retained.': 'Время соединения истекло. Проверьте сеть и повторите; оригинал сохранён.',
  'Phone action failed: {error}. No media was changed.':
      'Действие на телефоне не выполнено: {error}. Медиафайлы не изменялись.',
  'Media permission denied on phone: {error}. No media was changed.':
      'Доступ к медиафайлам на телефоне запрещён: {error}. Медиафайлы не изменялись.',
  'Original media not found on phone: {error}. No media was changed.':
      'Оригинал медиафайла не найден на телефоне: {error}. Медиафайлы не изменялись.',
  'Invalid media URI on phone: {error}. No media was changed.':
      'Недопустимый URI медиафайла на телефоне: {error}. Медиафайлы не изменялись.',
  'Android media provider error: {error}. No media was changed.':
      'Ошибка поставщика медиа Android: {error}. Медиафайлы не изменялись.',
  'Selected item changed or is invalid: {error}. Select it again; original retained.':
      'Выбранный элемент изменился или недопустим: {error}. Выберите его снова; оригинал сохранён.',
  'Transfer unverified: {error}': 'Передача не проверена: {error}',
  'Session expired. Select the items again and retry; the original is retained.':
      'Сеанс истёк. Выберите элементы снова и повторите; оригинал сохранён.',
  'This selection was already used. Select the item again; the original is retained.':
      'Этот выбор уже использован. Выберите элемент снова; оригинал сохранён.',
  'The selected item changed on the phone. Select it again; the original is retained.': 'Выбранный элемент изменился на телефоне. Выберите его снова; оригинал сохранён.',
  'Enter receiver IP address': 'Введите IP-адрес компьютера',
  'Invalid port': 'Неверный порт',
  'Incoming transfers': 'Входящие передачи',
  'No incoming transfers yet. Approved files appear here.':
      'Входящих передач пока нет. Принятые файлы появятся здесь.',
  'Pairing uses port 49328 and runs only while this screen is listening.': 'Сопряжение использует порт 49328 и работает только пока этот экран ожидает подключения.',
  'Desktop certificate SHA-256 fingerprint':
      'Отпечаток сертификата компьютера SHA-256',
  'Pairing is listening on {address}:{port}. On the Android phone, open Pair devices, enter this address, and tap Connect. Waiting for a request…': 'Сопряжение ожидает на {address}:{port}. На телефоне Android откройте «Сопряжение устройств», укажите этот адрес и нажмите «Подключиться». Ожидание запроса…',
  'Pairing succeeded. Start the receiver in the companion screen.': 'Сопряжение выполнено. Запустите приёмник на экране копирования с Android.',
  'Manual fingerprint entry is not required. Compare the peer fingerprint after the secure handshake if you want extra confirmation.': 'Вводить отпечаток вручную не требуется. При желании сравните отпечаток собеседника после защищённого рукопожатия.',
  'On the desktop, start pairing. On the phone, enter the desktop address shown there and tap Connect.': 'На компьютере запустите сопряжение. На телефоне укажите показанный там адрес компьютера и нажмите «Подключиться».',
  'On the phone, open Pair devices, enter this address, and tap Connect.': 'На телефоне откройте «Сопряжение устройств», укажите этот адрес и нажмите «Подключиться».',
  'Network address': 'Сетевой адрес',
  'Listening': 'Ожидание',
  'Stopped': 'Остановлено',
  'Starting': 'Запуск',
  'Stopping': 'Остановка',
  'Certificate': 'Сертификат',
  'Pairing': 'Сопряжение',
  'Receiver': 'Приёмник',
  'Failed state': 'Ошибка',
  'Pairing port': 'Порт сопряжения',
  'Desktop network address': 'Сетевой адрес компьютера',
  'Destination: {path}': 'Папка назначения: {path}',
  'Pair a phone before starting the receiver.':
      'Сопрягите телефон перед запуском приёмника.',
  'Receiver port': 'Порт приёмника',
  'Phone originals': 'Оригиналы на телефоне',
  'Paired desktop': 'Сопряжённый компьютер',
  'Desktop pairing': 'Сопряжение на компьютере',
  'Connect to another device': 'Подключиться к другому устройству',
  'Pairing failed.': 'Сопряжение не удалось.',
  'Pairing is listening…': 'Сопряжение ожидает подключения…',
  'This fingerprint identifies this desktop. Compare it with the paired desktop shown on the phone if you want extra confirmation.': 'Этот отпечаток идентифицирует компьютер. При желании сравните его с отпечатком сопряжённого компьютера на телефоне.',
  'Could not start the listener on {address}:{port}: {error}':
      'Не удалось запустить прослушивание на {address}:{port}: {error}',
  'Could not start the listener on {address}:{port}. Check the address, port and firewall, then try again.': 'Не удалось запустить прослушивание на {address}:{port}. Проверьте адрес, порт и брандмауэр и повторите попытку.',
  '{name}\n{size} bytes\n{uri}\n\nSave in {destination}?':
      '{name}\n{size} байт\n{uri}\n\nСохранить в {destination}?',
  '{verified}/{total} receiver-verified copies; phone originals retained.': 'Проверено приёмником: {verified}/{total}; оригиналы на телефоне сохранены.',
  'Compare this code with the other device:\n\n{code}\n\nPeer certificate SHA-256:\n{fingerprint}\n\nOnly confirm if the codes match.': 'Сравните этот код с кодом на другом устройстве:\n\n{code}\n\nОтпечаток сертификата собеседника SHA-256:\n{fingerprint}\n\nПодтверждайте только если коды совпадают.',
  'Pairing mode started.': 'Режим сопряжения запущен.',
  'Waiting for Android device on {address}:{port}…':
      'Ожидание подключения Android-устройства на {address}:{port}…',
  'Waiting for Android device.': 'Ожидание Android-устройства.',
  'Verification code displayed. Waiting for confirmation…':
      'Код подтверждения показан. Ожидание подтверждения…',
  'Waiting for confirmation…': 'Ожидание подтверждения…',
  'Pairing completed successfully. Device added.':
      'Сопряжение успешно завершено. Устройство добавлено.',
  'Trusted device saved.': 'Доверенное устройство сохранено.',
  'Pairing canceled by user.': 'Сопряжение отменено пользователем.',
  'Pairing mode stopped without completion.':
      'Режим сопряжения остановлен без завершения.',
  'Completed': 'Завершено',
  'Paired': 'Сопряжено',
  'Ready': 'Готово',
  'Not paired': 'Не сопряжено',
  'Temporary pairing listener stopped normally.':
      'Временный слушатель сопряжения остановлен в штатном режиме.',
  'Next steps to receive files': 'Следующие шаги для приёма файлов',
  '1. The phone is paired.': '1. Телефон сопряжён.',
  '2. The pairing listener may now be stopped normally (TCP 49328 is closed).':
      '2. Временный слушатель сопряжения остановлен в штатном режиме (порт TCP 49328 закрыт).',
  '3. Select the paired Android phone in the receiver.':
      '3. Выберите сопряжённый телефон Android в приёмнике.',
  '4. Choose an approved destination folder.':
      '4. Выберите подтверждённую папку назначения.',
  '5. Start the read-only receiver on TCP 49329.':
      '5. Запустите приёмник только для чтения на TCP 49329.',
  '6. Confirm the receiver displays its actual Listening state.':
      '6. Убедитесь, что приёмник перешёл в состояние «Ожидает» (Listening).',
  '7. Select and send a file from Android.':
      '7. Выберите и отправьте файл с Android.',
  '8. Approve the exact incoming file on desktop.':
      '8. Подтвердите точный входящий файл на компьютере.',
  '9. Verify the completed copy.': '9. Проверьте скопированный файл.',
  'Continue to receiver': 'Перейти к приёмнику',
  'Start pairing again': 'Запустить сопряжение повторно',
  'Paired device: {name}. Temporary pairing listener is stopped.':
      'Сопряжённое устройство: {name}. Временный слушатель сопряжения остановлен.',
  'Pairing listener stopped normally. Ready to receive files.':
      'Слушатель сопряжения остановлен в штатном режиме. Готово к приёму файлов.',
  'Pair another device': 'Сопрячь другое устройство',
  'Select media': 'Выбор медиа',
  'Selected: {count} / {max}': 'Выбрано: {count} из {max}',
  'Showing photos allowed by system. Tap to select more.':
      'Показаны разрешённые системой файлы. Нажмите, чтобы добавить.',
  'Manage': 'Управление',
  'Loading media…': 'Загрузка медиа…',
  'Media access is required to choose photos and videos.':
      'Для выбора фото и видео требуется доступ к медиафайлам.',
  'Grant access': 'Разрешить доступ',
  'No media files found.': 'Медиафайлы не найдены.',
  'No photos found.': 'Фотографии не найдены.',
  'No videos found.': 'Видео не найдены.',
  'Select media items': 'Выберите медиафайлы',
  'Selected: {count}': 'Выбрано: {count}',
  'Select ({count})': 'Выбрать ({count})',
  'Maximum of {max} items reached': 'Достигнут максимум элементов: {max}',
  'Size: {size}': 'Размер: {size}',
  'Type: {type}': 'Тип: {type}',
  'Duration: {duration}': 'Длительность: {duration}',
  'Not attempted: {name}. Transfer stopped; original retained.':
      'Не выполнялось: {name}. Передача остановлена; оригинал сохранён.',
  'Insufficient disk space on destination. Free up disk space and try again.':
      'Недостаточно свободного места на диске назначения. Освободите место и повторите попытку.',
  'File system error on destination: {error}':
      'Ошибка файловой системы в папке назначения: {error}',
  'Paired computer': 'Сопряжённый компьютер',
  'Pair another computer': 'Сопрячь другой компьютер',
  'Rename paired computer': 'Переименовать сопряжённый компьютер',
  'Rename device': 'Переименовать устройство',
  'Device name': 'Имя устройства',
  'Save': 'Сохранить',
  'Advanced network settings': 'Расширенные настройки сети',
  'Manual IP/port override and certificates':
      'Ручная настройка IP/порта и сертификаты',
  'Target endpoint: {host}:{port}': 'Целевой адрес: {host}:{port}',
  'No desktop endpoint set. Configure below.':
      'Адрес компьютера не задан. Настройте ниже.',
  'Select a paired computer to copy originals.':
      'Выберите сопряжённый компьютер для копирования оригиналов.',
  'Device: {name}': 'Устройство: {name}',
  'Android phone': 'Телефон Android',
  'Windows PC': 'Компьютер Windows',
  'Accept batch of Android originals?': 'Принять группу оригиналов с Android?',
  'Total: {count} file(s), {size}': 'Всего: {count} файлов, {size}',
  'Manifest items:': 'Файлы в пакете:',
  'Collapse list': 'Свернуть список',
  'Expand list': 'Развернуть список',
  'Accept all': 'Принять все',
  'Reject all': 'Отклонить все',
  'Strict per-file approval': 'Строгое подтверждение для каждого файла',
  'Prompt for every single file even during batch transfers': 'Запрашивать подтверждение для каждого файла даже при пакетной передаче',
  'Transfer log': 'Журнал передачи',
  'View details': 'Подробнее',
  'Selected: {count} ({size})': 'Выбрано: {count} ({size})',
  'Preparing transfer…': 'Подготовка к передаче…',
  'Awaiting desktop approval…': 'Ожидание подтверждения на компьютере…',
  'Transferring file {current} of {total}…': 'Передача файла {current} из {total}…',
  'Verifying SHA-256…': 'Проверка SHA-256…',
  'files': 'файлов',
  'Speed': 'Скорость',
  'Elapsed': 'Прошло',
  'Remaining': 'Осталось',
  'No log entries recorded for this transfer.': 'Нет записей в журнале для этой передачи.',
  'Completed: {completed}/{total} ({verifiedBytes} / {totalBytes})': 'Завершено: {completed}/{total} ({verifiedBytes} / {totalBytes})',
  'Failed: {count}': 'С ошибкой: {count}',
  'Verified copy': 'Проверенная копия',
  'Transfer failed': 'Передача не удалась',
  'Cancelled': 'Отменено',
  'Not attempted': 'Не выполнялось',
  'Transfer history': 'История передач',
  'History is retained for the current application session.':
      'История сохраняется в течение текущего сеанса приложения.',
  'No transfer history yet.': 'История передач пока пуста.',
  'Completed transfers will appear here.':
      'Завершённые передачи будут отображаться здесь.',
  'Clear history': 'Очистить историю',
  'Clear transfer history?': 'Очистить историю передач?',
  'All recorded transfer logs for this session will be cleared.':
      'Все записи журнала передач для этого сеанса будут удалены.',
  'Latest transfer': 'Последняя передача',
  '{completed} of {total} files verified ({bytes})':
      '{completed} из {total} файлов проверено ({bytes})',
  'No individual file details recorded for this session.':
      'Для этого сеанса нет подробных записей о файлах.',
  'Received': 'Получено',
  'Sent': 'Отправлено',
};
