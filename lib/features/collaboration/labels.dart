import '../../l10n/app_localizations.dart';

/// Feature-local strings keep the optional client independent of generated code.
extension CollaborationLabels on AppLocalizations {
  String _label(String en, String de, String zh) => switch (localeName) {
    'de' => de,
    'zh' => zh,
    _ => en,
  };

  String get sharedTrips => _label('Shared trips', 'Geteilte Reisen', '共編行程');
  String get shareLive =>
      _label('Start a shared plan', 'Gemeinsamen Plan erstellen', '建立共編行程');
  String get collabName =>
      _label('Your display name', 'Dein Anzeigename', '你的暱稱');
  String get serverOrigin => _label('Server URL', 'Serveradresse', '共編伺服器網址');
  String get createKey =>
      _label('Server creation key', 'Erstellungsschlüssel', '伺服器建立金鑰');
  String get scopeWarning => _label(
    'Only the trip title, your name and the stops selected below go to this server. Its operator can read them. Apply shared edits to this trip after review.',
    'Der Server erhält nur Reisetitel, Anzeigename und die ausgewählten Stationen. Der Betreiber kann sie lesen. Änderungen nach Prüfung in die Reise übernehmen.',
    '伺服器管理者可讀取旅程名稱、你的暱稱和下方勾選的行程。原旅行會連結這份共編行程，確認後才會將變更套用到本機。',
  );
  String get joinLink => _label(
    'Invitation or private access link',
    'Einladung oder persönlicher Zugangslink',
    '邀請連結或個人存取連結',
  );
  String get trustOrigin => _label(
    'Check the server address before connecting. Only use a server you trust.',
    'Prüfe die Adresse. Verbinde dich nur mit einem vertrauenswürdigen Server.',
    '連線前請核對網址，只使用你信任的伺服器。',
  );
  String get joinPlan => _label('Join trip', 'Reise beitreten', '加入共編');
  String get resumePlan => _label('Reopen', 'Erneut öffnen', '重新開啟');
  String get liveOwner => _label('Owner', 'Leitung', '主揪');
  String get liveEditor => _label('Can edit', 'Bearbeiten', '可編輯');
  String get liveViewer => _label('View only', 'Nur ansehen', '可檢視');
  String get liveMembers => _label('Members', 'Mitglieder', '成員');
  String get inviteMember =>
      _label('Invite a member', 'Mitglied einladen', '邀請旅伴');
  String get linkHint => _label(
    'One use within 24 hours. Open with Pappus or paste into Shared trips.',
    'Einmalig 24 Stunden gültig. In Pappus öffnen oder unter Geteilte Reisen einfügen.',
    '24 小時內限用一次。用 Pappus 開啟，或將連結貼到「共編行程」。',
  );
  String get accessTitle =>
      _label('Private access link', 'Persönlicher Zugangslink', '個人存取連結');
  String get accessHint => _label(
    'Keep this private backup in case you lose access. Anyone with it can act as you. Never use it to invite others.',
    'Bewahre diesen Link als private Sicherung auf. Er gewährt deine Rechte. Niemals als Einladung teilen.',
    '請私下備份此連結，換裝置或遺失連線時可用它恢復身分。持有者可使用你的權限，請勿拿來邀請朋友。',
  );
  String get copyAccess => _label('Copy link', 'Link kopieren', '複製連結');
  String get copyOk => _label('Copied', 'Kopiert', '已複製');
  String get invalidLink => _label(
    'Check the link, server address and required fields.',
    'Link, Serveradresse und Pflichtfelder prüfen.',
    '請檢查連結、伺服器網址和必填欄位。',
  );
  String get badKey => _label(
    'Check the key or request a new invitation. Links expire after one use or 24 hours.',
    'Schlüssel prüfen oder erneut einladen lassen. Einladungen gelten einmalig für 24 Stunden.',
    '請確認金鑰或個人連結。邀請限用一次，24 小時後需重新取得。',
  );
  String get invalidFields => _label(
    'Check the titles, day numbers and field lengths. Up to 1,000 stops are supported.',
    'Titel, Tagesnummern und Feldlängen prüfen. Maximal 1.000 Stationen.',
    '請檢查名稱、天數及欄位長度。行程最多 1,000 筆。',
  );
  String get liveOffline => _label(
    'Cannot confirm the latest version. Check the server and refresh before editing.',
    'Aktueller Stand unbekannt. Server prüfen und vor dem Bearbeiten aktualisieren.',
    '無法確認最新版本，請檢查連線並重新整理後再編輯。',
  );
  String get liveConflict => _label(
    'The plan changed. Your change was not applied. Review the latest version and try again.',
    'Der Plan wurde geändert. Deine Änderung wurde nicht übernommen. Bitte erneut prüfen.',
    '行程已有其他修改，這次操作未套用。請核對最新版本後再試。',
  );
  String get accessEnded => _label(
    'Access ended or the shared plan was closed.',
    'Zugriff beendet oder gemeinsamer Plan geschlossen.',
    '已失去存取權或共編行程已關閉。',
  );
  String get liveUpdated =>
      _label('Plan updated', 'Plan aktualisiert', '已同步最新行程');
  String get changeRole => _label(
    'Your permission changed',
    'Deine Rechte wurden geändert',
    '你的共編權限已變更',
  );
  String get liveJoined => _label('Joined the trip', 'Beigetreten', '已加入行程');
  String get leavePlan =>
      _label('Leave shared trip', 'Reise verlassen', '退出共編');
  String get closePlan =>
      _label('Delete shared plan', 'Gemeinsamen Plan löschen', '刪除共編行程');
  String get closeWarning => _label(
    'Everyone loses access. Local copies are kept.',
    'Alle verlieren den Zugriff. Lokale Kopien bleiben erhalten.',
    '所有人將失去存取權，已另存的本機副本仍會保留。',
  );
  String get savePlan =>
      _label('Save a local copy', 'Lokale Kopie speichern', '另存本機副本');
  String get copySaved => _label(
    'A separate trip was saved on this device.',
    'Separate Reise auf diesem Gerät gespeichert.',
    '已另存為獨立的本機旅行。',
  );
  String get moveEarlier => _label('Move up', 'Nach oben', '往上移');
  String get moveLater => _label('Move down', 'Nach unten', '往下移');
  String get stopDelete => _label(
    'Delete this stop for everyone?',
    'Station für alle löschen?',
    '要從共編行程移除這一站嗎？',
  );
  String get emptyPlan =>
      _label('No stops yet', 'Noch keine Stationen', '目前還沒有行程');
  String get forgetSession =>
      _label('Forget on this device', 'Auf diesem Gerät vergessen', '從此裝置移除連線');
  String get draftLabel =>
      _label('Unsaved stop', 'Nicht gespeichert', '未儲存的行程');

  String get sessionWarning => _label(
    'Device storage unavailable. Back up your access link. Check local changes before syncing again after restart.',
    'Speicher nicht verfügbar. Zugangslink sichern und lokale Änderungen nach Neustart prüfen.',
    '裝置無法讀取或儲存連線。請備份個人存取連結，重啟後再套用前請檢查本機是否已有相同景點。',
  );
  String get applyToTrip => _label(
    'Apply to linked trip',
    'In verknüpfte Reise übernehmen',
    '套用至連結的本機行程',
  );
  String get applyWarning => _label(
    'Add new stops and update unchanged places in the original trip? Local edits, deleted stops, groups, alternatives, transport and existing order are preserved.',
    'Neue Stationen und unveränderte Orte übernehmen? Lokale Änderungen, entfernte Orte, Gruppen, Alternativen, Fahrten und Reihenfolge bleiben erhalten.',
    '要新增共編景點並更新本機未修改的一般景點嗎？本機改過的景點、共編已刪除的景點、群組、備案、交通和既有排序都會保留。',
  );
  String applied(int changed, int skipped) => _label(
    'Applied $changed · Skipped $skipped',
    '$changed übernommen · $skipped übersprungen',
    '已套用 $changed 筆，略過 $skipped 筆',
  );
  String get cannotSync => _label(
    'Cannot match this trip or stop. Check the original.',
    'Reise oder Station prüfen. Zuordnung nicht möglich.',
    '無法安全對應，請確認本機行程與景點。',
  );
  String get useLocalStop =>
      _label('Review local version', 'Lokale Version prüfen', '檢視本機版本並送出');
  String get linkTrip => _label(
    'Save as linked trip',
    'Als verknüpfte Reise speichern',
    '儲存為連結的本機行程',
  );
  String get tripLinked => _label('Trip linked', 'Reise verknüpft', '已連結本機行程');
  String get currentStop =>
      _label('Current shared stop', 'Aktuelle Station', '目前的共編版本');
  String get newStopWarning => _label(
    'This will add a new stop. Check for duplicates first.',
    'Neue Station. Bitte zuerst auf Duplikate prüfen.',
    '儲存後會新增一站，請先確認沒有重複。',
  );
  String get lastEditor => _label('Last edit', 'Zuletzt geändert', '最後修改');
  String roleLabel(String role) => switch (role) {
    'owner' => liveOwner,
    'editor' => liveEditor,
    _ => liveViewer,
  };
}
