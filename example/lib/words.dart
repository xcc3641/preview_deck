import 'package:flutter/foundation.dart';

final locale = ValueNotifier('en');

const _words = {
  'teas': ['Teas', 'Tees', 'Thés', 'お茶'],
  'green': [
    'Green, fresh and grassy',
    'Grün, frisch und grasig',
    'Vert, frais et herbacé',
    '緑茶、さわやか',
  ],
  'oolong': [
    'Half black, floral',
    'Halbfermentiert, blumig',
    'Bleu-vert, floral',
    '烏龍茶、花の香り',
  ],
  'rooibos': [
    'No caffeine, sweet',
    'Koffeinfrei, süßlich',
    'Sans théine, doux',
    'ノンカフェイン、甘め',
  ],
  'mint': [
    'Herbs from the garden',
    'Kräuter aus dem Garten',
    'Herbes du jardin',
    '庭のハーブ',
  ],
  'min': ['min', 'Min.', 'min', '分'],
  'steep': ['Steeping time', 'Ziehzeit', 'Temps d’infusion', '抽出時間'],
  'start': ['Start timer', 'Timer starten', 'Lancer le minuteur', 'タイマーを開始'],
  'note': ['Note', 'Notiz', 'Note', 'メモ'],
  'ready': [
    'Your tea is ready',
    'Dein Tee ist fertig',
    'Votre thé est prêt',
    'お茶が入りました',
  ],
  'enjoy': [
    'Take the leaves out now, or it turns bitter.',
    'Nimm die Blätter jetzt heraus, sonst wird er bitter.',
    'Retirez les feuilles maintenant, sinon il devient amer.',
    '今すぐ茶葉を取り出してください。苦くなります。',
  ],
  'done': ['Done', 'Fertig', 'Terminé', '完了'],
  'again': ['One more minute', 'Noch eine Minute', 'Encore une minute', 'あと1分'],
  'shop': ['Shop', 'Laden', 'Boutique', 'ショップ'],
  'box': [
    'Tea box, 12 kinds',
    'Teekiste mit 12 Sorten',
    'Coffret de 12 thés',
    'お茶12種セット',
  ],
  'order': ['Order', 'Zahlungspflichtig bestellen', 'Commander', '注文する'],
  'notes': ['Notes', 'Notizen', 'Notes', 'メモ帳'],
  'note1': [
    'Two minutes are enough. Water at 70 °C.',
    'Zwei Minuten reichen. Wasser mit 70 °C.',
    'Deux minutes suffisent. Eau à 70 °C.',
    '2分で十分。お湯は70℃。',
  ],
  'note2': [
    'Third infusion was the best one.',
    'Der dritte Aufguss war der beste.',
    'La troisième infusion était la meilleure.',
    '三煎目がいちばんおいしかった。',
  ],
  'settings': ['Settings', 'Einstellungen', 'Réglages', '設定'],
  'sound': [
    'Sound when ready',
    'Ton, wenn fertig',
    'Son à la fin',
    '完了時に音を鳴らす',
  ],
  'strong': [
    'I like it strong',
    'Ich mag ihn stark',
    'Je l’aime corsé',
    '濃いめが好き',
  ],
  'member': ['Member', 'Mitglied', 'Membre', '会員'],
};

/// The word in the language that is switched on.
String tr(String key) =>
    _words[key]![const ['en', 'de', 'fr', 'ja'].indexOf(locale.value)];
