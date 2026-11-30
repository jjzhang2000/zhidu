// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Japanese (`ja`).
class AppLocalizationsJa extends AppLocalizations {
  AppLocalizationsJa([String locale = 'ja']) : super(locale);

  @override
  String get appTitle => '智読';

  @override
  String get settingsTitle => '設定';

  @override
  String get aiConfigTitle => 'AI';

  @override
  String get aiConfigScreenTitle => 'AI構成';

  @override
  String get readThinThick => '最初に薄く読んでから厚くする';

  @override
  String get themeSettingTitle => 'テーマ';

  @override
  String get languageSettingTitle => '言語';

  @override
  String get aboutTitle => 'アプリについて';

  @override
  String get themeModeSystem => 'システム';

  @override
  String get themeModeLight => 'ライト';

  @override
  String get themeModeDark => 'ダーク';

  @override
  String get languageModeFollowSystem => 'システムに従う';

  @override
  String get languageModeManualSelect => 'ユーザー選択';

  @override
  String get languageModeSystemSubtitle => 'AI要約・翻訳・インターフェースをシステム言語に統一';

  @override
  String get languageModeManualSubtitle => 'AIとインターフェースの統一言語を手動で指定';

  @override
  String get selectLanguage => '言語の選択';

  @override
  String get aiLayeredReader => 'AI層別リーダー';

  @override
  String get search => 'タイトル/著者を検索';

  @override
  String get sortBy => '並び替え';

  @override
  String get sortLastRead => '最近読んだ順';

  @override
  String get sortAddedAsc => '追加日時（昇順）';

  @override
  String get sortAddedDesc => '追加日時（降順）';

  @override
  String get sortTitleAsc => 'タイトル（昇順）';

  @override
  String get sortTitleDesc => 'タイトル（降順）';

  @override
  String get sortAuthorAsc => '著者（昇順）';

  @override
  String get sortAuthorDesc => '著者（降順）';

  @override
  String get bookshelfEmpty => '本棚は空です';

  @override
  String get noRelatedBooks => '関連する書籍が見つかりません';

  @override
  String get tryOtherKeywords => '他のキーワードを試してください';

  @override
  String get clickToAddBooks => '右下のボタンをクリックして書籍を追加';

  @override
  String get confirmRemoval => '削除の確認';

  @override
  String removeConfirmation(String bookTitle) {
    return '本当に「$bookTitle」を本棚から削除しますか？';
  }

  @override
  String get cancel => 'キャンセル';

  @override
  String get remove => '削除';

  @override
  String get zhipuProvider => '智譜';

  @override
  String get qwenProvider => '通義千問';

  @override
  String get deepseekProvider => 'DeepSeek';

  @override
  String get minimaxProvider => 'MiniMax';

  @override
  String get ollamaProvider => 'Ollama（ローカル）';

  @override
  String get lmstudioProvider => 'LM Studio（ローカル）';

  @override
  String get chineseLanguage => '簡体中国語';

  @override
  String get englishLanguage => '英語';

  @override
  String get japaneseLanguage => '日本語';

  @override
  String get notConfiguredClickToSet => '未設定（クリックして設定）';

  @override
  String addedSuccessfully(String bookTitle) {
    return '追加済み: $bookTitle';
  }

  @override
  String removedSuccessfully(String bookTitle) {
    return '削除済み《$bookTitle》';
  }

  @override
  String get themeModeSystemSubtitle => 'システムのテーマ設定に自動的に従う';

  @override
  String get themeModeLightSubtitle => '常にライトテーマを使用';

  @override
  String get themeModeDarkSubtitle => '常にダークテーマを使用';

  @override
  String get testing => 'テスト中...';

  @override
  String get saving => '保存中...';

  @override
  String get failed => '失敗';

  @override
  String get version => 'バージョン';

  @override
  String get aiServiceSettings => 'AIサービス設定';

  @override
  String get importBook => '書籍をインポート';

  @override
  String get aiProvider => 'AIプロバイダー';

  @override
  String get apiKey => 'APIキー';

  @override
  String get model => 'モデル';

  @override
  String get baseUrl => 'ベースURL';

  @override
  String promptTranslateHtml(String content, String chapterTitle) {
    return '$content|$chapterTitle';
  }

  @override
  String get librarySettingsTitle => '書庫';

  @override
  String get calibreLibraryLocation => 'Calibre ライブラリの場所：';

  @override
  String get noLibraries => '未設定';

  @override
  String get browse => '参照';

  @override
  String get refresh => '更新';

  @override
  String get clearBookshelf => '本棚を空にする';

  @override
  String get clearBookshelfConfirmation => '本棚のすべての書籍を削除しますか？この操作は取り消せません。';

  @override
  String get clearBookshelfDone => '本棚を空にしました';

  @override
  String get bookDetailsTitle => '書籍の詳細';

  @override
  String get noChaptersInfo => '章の情報がありません';

  @override
  String get readerTypographyFontSize => '文字';

  @override
  String get readerTypographyLineHeight => '行間';

  @override
  String get readerTypographyParagraphSpacing => '段落間隔';

  @override
  String get readerTypographyReset => 'リセット';

  @override
  String readerTypographyResetTooltip(String label) {
    return '$labelをリセット';
  }

  @override
  String get readerTypographySettings => 'レイアウト設定';

  @override
  String get readerPdfPageFit => 'ページのフィット';

  @override
  String get readerPdfFitContain => 'ページ全体';

  @override
  String get readerPdfFitWidth => '幅に合わせる';

  @override
  String get readerLoadingChapter => '章を読み込み中...';

  @override
  String get readerErrorTitle => 'エラーが発生しました';

  @override
  String get readerErrorNoContentOrPath => '章の内容またはファイルパスが指定されていません';

  @override
  String get readerErrorEmptyContent => '章の内容が空です';

  @override
  String readerErrorLoadFailed(String error) {
    return '章の内容を読み込めませんでした：$error';
  }

  @override
  String readerErrorIndexOutOfRange(String detail) {
    return '章インデックスが範囲外です（$detail）';
  }

  @override
  String get readerNoAbbreviationShort => '章が短いため要約は不要です';

  @override
  String get readerNoAbbreviation => '要約はまだありません';

  @override
  String get readerSameLanguageNoTranslation => '書籍の言語と翻訳先の言語が同じです';

  @override
  String get readerNoTranslationNeeded => '翻訳は不要です';

  @override
  String get readerTranslating => '翻訳中です。数秒かかる場合があります...';

  @override
  String get readerOcrPreparing => 'スキャンページの文字を認識しています。初回の全ページ認識は時間がかかる場合があります…';

  @override
  String readerOcrProgress(int done, int total) {
    return '$done/$total ページを認識しました';
  }

  @override
  String get readerAbbreviating => '要約を生成しています…';

  @override
  String get pdfNoPages => 'この PDF には表示できるページがありません';

  @override
  String get pdfOpenFailed => 'PDF ファイルを開けません';
}
