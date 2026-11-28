// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

struct LogitechMouseStrings {
    let title: String
    let caption: String
    let enableLabel: String
    let searching: String
    let noDevice: String
    let asleep: String
    let unsupported: String
    /// %@ is the other app's name.
    let conflictFormat: String
    let conflictUnknown: String
    let notPermitted: String
    let seized: String
    let charging: String
    let buttonsHeader: String
    let gestureButton: String
    let modeShiftButton: String
    let hapticPanel: String
    /// %@ is the button name as Mouse button shortcuts shows it.
    let bindFootnoteFormat: String
    let dpiToggle: String
    let wheelToggle: String
    let ratchetLabel: String
    let disengageLabel: String
    let torqueLabel: String
    let thumbwheelInvert: String
    /// Under the gesture button switch.
    let gestureHint: String
    /// A mouse that has not told its name.
    let fallbackName: String
}

extension FeatureStrings {
    static func logitechMouse(_ language: AppLanguage) -> LogitechMouseStrings {
        switch language {
        case .enUS: return .enUS
        case .ptBR: return .ptBR
        case .tr: return .tr
        case .ru: return .ru
        case .es: return .es
        case .sk: return .sk
        case .de: return .de
        case .fr: return .fr
        case .it: return .it
        case .ja: return .ja
        case .ko: return .ko
        case .zhHans: return .zhHans
        case .zhTW: return .zhTW
        case .zhHK: return .zhHK
        case .uk: return .uk
        }
    }
}

extension LogitechMouseStrings {
    func name(of control: LogitechControl) -> String {
        switch control {
        case .gesture: return gestureButton
        case .modeShift: return modeShiftButton
        case .hapticPanel: return hapticPanel
        }
    }

    static let enUS = LogitechMouseStrings(
        title: "Logitech mice",
        caption: "Turns the gesture, wheel mode and haptic buttons of Logitech MX mice into extra buttons, sets DPI and the wheel, and shows the battery.",
        enableLabel: "Logitech mouse support",
        searching: "Connecting…",
        noDevice: "No Logitech mouse found. Connect it through a Bolt receiver or Bluetooth.",
        asleep: "Asleep or out of range",
        unsupported: "This mouse has no buttons that can be reassigned.",
        conflictFormat: "%@ is controlling this mouse. Quit it to use these settings here.",
        conflictUnknown: "Another app keeps taking these buttons back.",
        notPermitted: "macOS refused access to the mouse. Allow Vorssaint in Privacy & Security › Input Monitoring.",
        seized: "Another app has taken exclusive control of the mouse.",
        charging: "Charging",
        buttonsHeader: "Extra buttons",
        gestureButton: "Gesture button",
        modeShiftButton: "Wheel mode button",
        hapticPanel: "Haptic panel",
        bindFootnoteFormat: "Assign it in Mouse button shortcuts as %@.",
        dpiToggle: "Set pointer resolution (DPI)",
        wheelToggle: "Set scroll wheel behavior",
        ratchetLabel: "Ratchet mode",
        disengageLabel: "Free spin threshold",
        torqueLabel: "Ratchet force",
        thumbwheelInvert: "Reverse thumb wheel direction",
        gestureHint: "Recent MX mice already send this as Button 6 on their own. Turn it on only if yours does not.",
        fallbackName: "Logitech mouse"
    )

    static let ptBR = LogitechMouseStrings(
        title: "Mouses Logitech",
        caption: "Transforma os botões de gesto, de modo da roda e háptico dos mouses Logitech MX em botões extras, ajusta DPI e a roda, e mostra a bateria.",
        enableLabel: "Suporte a mouses Logitech",
        searching: "Conectando…",
        noDevice: "Nenhum mouse Logitech encontrado. Conecte-o por um receptor Bolt ou Bluetooth.",
        asleep: "Em repouso ou fora de alcance",
        unsupported: "Este mouse não tem botões que possam ser reatribuídos.",
        conflictFormat: "%@ está controlando este mouse. Feche-o para usar estes ajustes aqui.",
        conflictUnknown: "Outro app continua retomando estes botões.",
        notPermitted: "O macOS negou acesso ao mouse. Permita o Vorssaint em Privacidade e Segurança › Monitoramento de Entrada.",
        seized: "Outro app assumiu o controle exclusivo do mouse.",
        charging: "Carregando",
        buttonsHeader: "Botões extras",
        gestureButton: "Botão de gesto",
        modeShiftButton: "Botão de modo da roda",
        hapticPanel: "Painel háptico",
        bindFootnoteFormat: "Atribua-o em Atalhos dos botões do mouse como %@.",
        dpiToggle: "Definir resolução do ponteiro (DPI)",
        wheelToggle: "Definir comportamento da roda",
        ratchetLabel: "Modo catraca",
        disengageLabel: "Limite de giro livre",
        torqueLabel: "Força da catraca",
        thumbwheelInvert: "Inverter a direção da roda lateral",
        gestureHint: "Mouses MX recentes já enviam este botão como Botão 6 sozinhos. Ative apenas se o seu não enviar.",
        fallbackName: "Mouse Logitech"
    )

    static let tr = LogitechMouseStrings(
        title: "Logitech fareler",
        caption: "Logitech MX farelerin hareket, tekerlek modu ve dokunsal düğmelerini ek düğmelere çevirir, DPI ve tekerleği ayarlar, pili gösterir.",
        enableLabel: "Logitech fare desteği",
        searching: "Bağlanıyor…",
        noDevice: "Logitech fare bulunamadı. Bolt alıcısı veya Bluetooth ile bağlayın.",
        asleep: "Uykuda veya kapsama dışında",
        unsupported: "Bu farede yeniden atanabilen düğme yok.",
        conflictFormat: "%@ bu fareyi kontrol ediyor. Bu ayarları burada kullanmak için ondan çıkın.",
        conflictUnknown: "Başka bir uygulama bu düğmeleri geri almaya devam ediyor.",
        notPermitted: "macOS fareye erişimi reddetti. Gizlilik ve Güvenlik › Girdi İzleme’de Vorssaint’e izin verin.",
        seized: "Başka bir uygulama farenin özel denetimini aldı.",
        charging: "Şarj oluyor",
        buttonsHeader: "Ek düğmeler",
        gestureButton: "Hareket düğmesi",
        modeShiftButton: "Tekerlek modu düğmesi",
        hapticPanel: "Dokunsal panel",
        bindFootnoteFormat: "Fare düğmesi kısayollarında %@ olarak atayın.",
        dpiToggle: "İşaretçi çözünürlüğünü ayarla (DPI)",
        wheelToggle: "Kaydırma tekerleği davranışını ayarla",
        ratchetLabel: "Mandal modu",
        disengageLabel: "Serbest dönüş eşiği",
        torqueLabel: "Mandal kuvveti",
        thumbwheelInvert: "Başparmak tekerleğinin yönünü ters çevir",
        gestureHint: "Yeni MX fareler bunu zaten kendiliğinden Düğme 6 olarak gönderir. Yalnızca sizinki göndermiyorsa açın.",
        fallbackName: "Logitech fare"
    )

    static let ru = LogitechMouseStrings(
        title: "Мыши Logitech",
        caption: "Превращает кнопку жестов, кнопку режима колеса и тактильную кнопку мышей Logitech MX в дополнительные кнопки, задаёт DPI и колесо и показывает заряд.",
        enableLabel: "Поддержка мышей Logitech",
        searching: "Подключение…",
        noDevice: "Мышь Logitech не найдена. Подключите её через приёмник Bolt или Bluetooth.",
        asleep: "В режиме сна или вне зоны действия",
        unsupported: "У этой мыши нет переназначаемых кнопок.",
        conflictFormat: "%@ управляет этой мышью. Закройте его, чтобы использовать эти настройки здесь.",
        conflictUnknown: "Другое приложение постоянно забирает эти кнопки.",
        notPermitted: "macOS запретила доступ к мыши. Разрешите Vorssaint в разделе «Конфиденциальность и безопасность › Мониторинг ввода».",
        seized: "Другое приложение получило монопольный доступ к мыши.",
        charging: "Заряжается",
        buttonsHeader: "Дополнительные кнопки",
        gestureButton: "Кнопка жестов",
        modeShiftButton: "Кнопка режима колеса",
        hapticPanel: "Тактильная панель",
        bindFootnoteFormat: "Назначьте её в «Сочетаниях кнопок мыши» как %@.",
        dpiToggle: "Задать разрешение указателя (DPI)",
        wheelToggle: "Настроить колесо прокрутки",
        ratchetLabel: "Пошаговый режим",
        disengageLabel: "Порог свободного вращения",
        torqueLabel: "Сила щелчков",
        thumbwheelInvert: "Обратное направление бокового колеса",
        gestureHint: "Новые мыши MX уже сами передают её как кнопку 6. Включайте, только если ваша этого не делает.",
        fallbackName: "Мышь Logitech"
    )

    static let es = LogitechMouseStrings(
        title: "Ratones Logitech",
        caption: "Convierte los botones de gestos, de modo de la rueda y háptico de los ratones Logitech MX en botones extra, ajusta los DPI y la rueda y muestra la batería.",
        enableLabel: "Compatibilidad con ratones Logitech",
        searching: "Conectando…",
        noDevice: "No se encontró ningún ratón Logitech. Conéctalo con un receptor Bolt o por Bluetooth.",
        asleep: "En reposo o fuera de alcance",
        unsupported: "Este ratón no tiene botones reasignables.",
        conflictFormat: "%@ está controlando este ratón. Ciérralo para usar estos ajustes aquí.",
        conflictUnknown: "Otra app sigue recuperando estos botones.",
        notPermitted: "macOS denegó el acceso al ratón. Permite Vorssaint en Privacidad y seguridad › Monitorización de entrada.",
        seized: "Otra app ha tomado el control exclusivo del ratón.",
        charging: "Cargando",
        buttonsHeader: "Botones extra",
        gestureButton: "Botón de gestos",
        modeShiftButton: "Botón de modo de la rueda",
        hapticPanel: "Panel háptico",
        bindFootnoteFormat: "Asígnalo en Atajos de botones del ratón como %@.",
        dpiToggle: "Ajustar la resolución del puntero (DPI)",
        wheelToggle: "Ajustar el comportamiento de la rueda",
        ratchetLabel: "Modo trinquete",
        disengageLabel: "Umbral de giro libre",
        torqueLabel: "Fuerza del trinquete",
        thumbwheelInvert: "Invertir la dirección de la rueda lateral",
        gestureHint: "Los ratones MX recientes ya lo envían como Botón 6 por sí solos. Actívalo solo si el tuyo no lo hace.",
        fallbackName: "Ratón Logitech"
    )

    static let sk = LogitechMouseStrings(
        title: "Myši Logitech",
        caption: "Z tlačidla gest, tlačidla režimu kolieska a haptického tlačidla myší Logitech MX urobí ďalšie tlačidlá, nastaví DPI a koliesko a zobrazí batériu.",
        enableLabel: "Podpora myší Logitech",
        searching: "Pripája sa…",
        noDevice: "Nenašla sa žiadna myš Logitech. Pripojte ju cez prijímač Bolt alebo Bluetooth.",
        asleep: "V režime spánku alebo mimo dosahu",
        unsupported: "Táto myš nemá tlačidlá, ktoré sa dajú preradiť.",
        conflictFormat: "%@ ovláda túto myš. Ukončite ho, ak chcete tieto nastavenia používať tu.",
        conflictUnknown: "Iná aplikácia si tieto tlačidlá stále berie späť.",
        notPermitted: "macOS zamietol prístup k myši. Povoľte Vorssaint v Súkromie a bezpečnosť › Monitorovanie vstupu.",
        seized: "Iná aplikácia prevzala výhradnú kontrolu nad myšou.",
        charging: "Nabíja sa",
        buttonsHeader: "Ďalšie tlačidlá",
        gestureButton: "Tlačidlo gest",
        modeShiftButton: "Tlačidlo režimu kolieska",
        hapticPanel: "Haptický panel",
        bindFootnoteFormat: "Priraďte ho v Skratkách tlačidiel myši ako %@.",
        dpiToggle: "Nastaviť rozlíšenie ukazovateľa (DPI)",
        wheelToggle: "Nastaviť správanie kolieska",
        ratchetLabel: "Krokový režim",
        disengageLabel: "Prah voľného otáčania",
        torqueLabel: "Sila krokovania",
        thumbwheelInvert: "Obrátiť smer bočného kolieska",
        gestureHint: "Novšie myši MX ho už samy posielajú ako Tlačidlo 6. Zapnite to, len ak to vaša nerobí.",
        fallbackName: "Myš Logitech"
    )

    static let de = LogitechMouseStrings(
        title: "Logitech-Mäuse",
        caption: "Macht Gestentaste, Radmodustaste und haptische Taste von Logitech-MX-Mäusen zu Zusatztasten, stellt DPI und Mausrad ein und zeigt den Akku.",
        enableLabel: "Unterstützung für Logitech-Mäuse",
        searching: "Verbinden …",
        noDevice: "Keine Logitech-Maus gefunden. Verbinde sie über einen Bolt-Empfänger oder Bluetooth.",
        asleep: "Im Ruhezustand oder außer Reichweite",
        unsupported: "Diese Maus hat keine neu belegbaren Tasten.",
        conflictFormat: "%@ steuert diese Maus. Beende es, um diese Einstellungen hier zu nutzen.",
        conflictUnknown: "Eine andere App holt sich diese Tasten immer wieder zurück.",
        notPermitted: "macOS hat den Zugriff auf die Maus verweigert. Erlaube Vorssaint unter Datenschutz & Sicherheit › Eingabeüberwachung.",
        seized: "Eine andere App hat die exklusive Kontrolle über die Maus übernommen.",
        charging: "Lädt",
        buttonsHeader: "Zusatztasten",
        gestureButton: "Gestentaste",
        modeShiftButton: "Radmodustaste",
        hapticPanel: "Haptisches Feld",
        bindFootnoteFormat: "Belege sie unter Maustasten-Kurzbefehle als %@.",
        dpiToggle: "Zeigerauflösung festlegen (DPI)",
        wheelToggle: "Mausradverhalten festlegen",
        ratchetLabel: "Rastermodus",
        disengageLabel: "Schwelle für Freilauf",
        torqueLabel: "Rasterstärke",
        thumbwheelInvert: "Daumenrad-Richtung umkehren",
        gestureHint: "Neuere MX-Mäuse senden sie bereits selbst als Taste 6. Schalte dies nur ein, wenn deine das nicht tut.",
        fallbackName: "Logitech-Maus"
    )

    static let fr = LogitechMouseStrings(
        title: "Souris Logitech",
        caption: "Transforme les boutons de geste, de mode de molette et haptique des souris Logitech MX en boutons supplémentaires, règle le DPI et la molette, et affiche la batterie.",
        enableLabel: "Prise en charge des souris Logitech",
        searching: "Connexion…",
        noDevice: "Aucune souris Logitech trouvée. Connectez-la via un récepteur Bolt ou en Bluetooth.",
        asleep: "En veille ou hors de portée",
        unsupported: "Cette souris n’a aucun bouton réattribuable.",
        conflictFormat: "%@ contrôle cette souris. Quittez-le pour utiliser ces réglages ici.",
        conflictUnknown: "Une autre app reprend sans cesse ces boutons.",
        notPermitted: "macOS a refusé l’accès à la souris. Autorisez Vorssaint dans Confidentialité et sécurité › Surveillance de l’entrée.",
        seized: "Une autre app a pris le contrôle exclusif de la souris.",
        charging: "En charge",
        buttonsHeader: "Boutons supplémentaires",
        gestureButton: "Bouton de geste",
        modeShiftButton: "Bouton de mode de molette",
        hapticPanel: "Panneau haptique",
        bindFootnoteFormat: "Attribuez-le dans Raccourcis des boutons de souris en tant que %@.",
        dpiToggle: "Régler la résolution du pointeur (DPI)",
        wheelToggle: "Régler le comportement de la molette",
        ratchetLabel: "Mode cranté",
        disengageLabel: "Seuil de rotation libre",
        torqueLabel: "Force des crans",
        thumbwheelInvert: "Inverser le sens de la molette latérale",
        gestureHint: "Les souris MX récentes l’envoient déjà d’elles-mêmes comme Bouton 6. Activez-le seulement si la vôtre ne le fait pas.",
        fallbackName: "Souris Logitech"
    )

    static let it = LogitechMouseStrings(
        title: "Mouse Logitech",
        caption: "Trasforma i pulsanti gesti, modalità rotella e aptico dei mouse Logitech MX in pulsanti extra, imposta DPI e rotella e mostra la batteria.",
        enableLabel: "Supporto mouse Logitech",
        searching: "Connessione…",
        noDevice: "Nessun mouse Logitech trovato. Collegalo tramite un ricevitore Bolt o Bluetooth.",
        asleep: "In stop o fuori portata",
        unsupported: "Questo mouse non ha pulsanti riassegnabili.",
        conflictFormat: "%@ sta controllando questo mouse. Chiudilo per usare queste impostazioni qui.",
        conflictUnknown: "Un’altra app continua a riprendersi questi pulsanti.",
        notPermitted: "macOS ha negato l’accesso al mouse. Consenti Vorssaint in Privacy e sicurezza › Monitoraggio dell’input.",
        seized: "Un’altra app ha preso il controllo esclusivo del mouse.",
        charging: "In carica",
        buttonsHeader: "Pulsanti extra",
        gestureButton: "Pulsante gesti",
        modeShiftButton: "Pulsante modalità rotella",
        hapticPanel: "Pannello aptico",
        bindFootnoteFormat: "Assegnalo in Scorciatoie dei pulsanti del mouse come %@.",
        dpiToggle: "Imposta la risoluzione del puntatore (DPI)",
        wheelToggle: "Imposta il comportamento della rotella",
        ratchetLabel: "Modalità a scatti",
        disengageLabel: "Soglia di rotazione libera",
        torqueLabel: "Forza degli scatti",
        thumbwheelInvert: "Inverti la direzione della rotella laterale",
        gestureHint: "I mouse MX recenti lo inviano già da soli come Pulsante 6. Attivalo solo se il tuo non lo fa.",
        fallbackName: "Mouse Logitech"
    )

    static let ja = LogitechMouseStrings(
        title: "Logitech マウス",
        caption: "Logitech MX マウスのジェスチャーボタン、ホイールモードボタン、触覚ボタンを追加ボタンとして使えるようにし、DPI とホイールを設定してバッテリーを表示します。",
        enableLabel: "Logitech マウスのサポート",
        searching: "接続中…",
        noDevice: "Logitech マウスが見つかりません。Bolt レシーバーまたは Bluetooth で接続してください。",
        asleep: "スリープ中または範囲外",
        unsupported: "このマウスには割り当て直せるボタンがありません。",
        conflictFormat: "%@ がこのマウスを制御しています。ここで設定を使うには終了してください。",
        conflictUnknown: "別のアプリがこれらのボタンを取り戻し続けています。",
        notPermitted: "macOS がマウスへのアクセスを拒否しました。「プライバシーとセキュリティ › 入力監視」で Vorssaint を許可してください。",
        seized: "別のアプリがマウスを排他的に制御しています。",
        charging: "充電中",
        buttonsHeader: "追加ボタン",
        gestureButton: "ジェスチャーボタン",
        modeShiftButton: "ホイールモードボタン",
        hapticPanel: "触覚パネル",
        bindFootnoteFormat: "「マウスボタンのショートカット」で %@ として割り当てます。",
        dpiToggle: "ポインタの解像度を設定 (DPI)",
        wheelToggle: "スクロールホイールの動作を設定",
        ratchetLabel: "ラチェットモード",
        disengageLabel: "フリースピンのしきい値",
        torqueLabel: "ラチェットの強さ",
        thumbwheelInvert: "サムホイールの方向を反転",
        gestureHint: "最近の MX マウスはこのボタンを自らボタン 6 として送信します。お使いのマウスが送信しない場合のみオンにしてください。",
        fallbackName: "Logitech マウス"
    )

    static let ko = LogitechMouseStrings(
        title: "Logitech 마우스",
        caption: "Logitech MX 마우스의 제스처 버튼, 휠 모드 버튼, 햅틱 버튼을 추가 버튼으로 만들고, DPI와 휠을 설정하며 배터리를 표시합니다.",
        enableLabel: "Logitech 마우스 지원",
        searching: "연결 중…",
        noDevice: "Logitech 마우스를 찾을 수 없습니다. Bolt 수신기나 Bluetooth로 연결하세요.",
        asleep: "절전 중이거나 범위를 벗어남",
        unsupported: "이 마우스에는 다시 지정할 수 있는 버튼이 없습니다.",
        conflictFormat: "%@이(가) 이 마우스를 제어하고 있습니다. 여기서 설정을 사용하려면 종료하세요.",
        conflictUnknown: "다른 앱이 이 버튼들을 계속 되가져갑니다.",
        notPermitted: "macOS가 마우스 접근을 거부했습니다. 개인정보 보호 및 보안 › 입력 모니터링에서 Vorssaint를 허용하세요.",
        seized: "다른 앱이 마우스를 독점적으로 제어하고 있습니다.",
        charging: "충전 중",
        buttonsHeader: "추가 버튼",
        gestureButton: "제스처 버튼",
        modeShiftButton: "휠 모드 버튼",
        hapticPanel: "햅틱 패널",
        bindFootnoteFormat: "마우스 버튼 단축키에서 %@(으)로 지정하세요.",
        dpiToggle: "포인터 해상도 설정(DPI)",
        wheelToggle: "스크롤 휠 동작 설정",
        ratchetLabel: "래칫 모드",
        disengageLabel: "프리 스핀 임계값",
        torqueLabel: "래칫 강도",
        thumbwheelInvert: "엄지 휠 방향 반전",
        gestureHint: "최신 MX 마우스는 이 버튼을 자체적으로 버튼 6으로 보냅니다. 사용 중인 마우스가 그렇지 않을 때만 켜세요.",
        fallbackName: "Logitech 마우스"
    )

    static let zhHans = LogitechMouseStrings(
        title: "罗技鼠标",
        caption: "将罗技 MX 鼠标的手势按键、滚轮模式按键和触感按键变为额外按键，设置 DPI 和滚轮，并显示电量。",
        enableLabel: "罗技鼠标支持",
        searching: "正在连接…",
        noDevice: "未找到罗技鼠标。请通过 Bolt 接收器或蓝牙连接。",
        asleep: "休眠中或超出范围",
        unsupported: "此鼠标没有可重新分配的按键。",
        conflictFormat: "%@ 正在控制此鼠标。退出它后才能在这里使用这些设置。",
        conflictUnknown: "另一个应用不断夺回这些按键。",
        notPermitted: "macOS 拒绝了对鼠标的访问。请在“隐私与安全性 › 输入监控”中允许 Vorssaint。",
        seized: "另一个应用独占了鼠标。",
        charging: "正在充电",
        buttonsHeader: "额外按键",
        gestureButton: "手势按键",
        modeShiftButton: "滚轮模式按键",
        hapticPanel: "触感面板",
        bindFootnoteFormat: "在“鼠标按键快捷键”中作为 %@ 分配。",
        dpiToggle: "设置指针分辨率 (DPI)",
        wheelToggle: "设置滚轮行为",
        ratchetLabel: "棘轮模式",
        disengageLabel: "自由滚动阈值",
        torqueLabel: "棘轮力度",
        thumbwheelInvert: "反转拇指滚轮方向",
        gestureHint: "较新的 MX 鼠标本身就会将它作为按键 6 发送。仅当你的鼠标不会这样做时才打开。",
        fallbackName: "罗技鼠标"
    )

    static let zhTW = LogitechMouseStrings(
        title: "羅技滑鼠",
        caption: "將羅技 MX 滑鼠的手勢按鈕、滾輪模式按鈕和觸感按鈕變成額外按鈕，設定 DPI 和滾輪，並顯示電量。",
        enableLabel: "羅技滑鼠支援",
        searching: "正在連線…",
        noDevice: "找不到羅技滑鼠。請透過 Bolt 接收器或藍牙連線。",
        asleep: "睡眠中或超出範圍",
        unsupported: "此滑鼠沒有可重新指定的按鈕。",
        conflictFormat: "%@ 正在控制此滑鼠。結束它後才能在這裡使用這些設定。",
        conflictUnknown: "另一個 App 不斷取回這些按鈕。",
        notPermitted: "macOS 拒絕存取滑鼠。請在「隱私權與安全性 › 輸入監控」中允許 Vorssaint。",
        seized: "另一個 App 已獨占控制滑鼠。",
        charging: "充電中",
        buttonsHeader: "額外按鈕",
        gestureButton: "手勢按鈕",
        modeShiftButton: "滾輪模式按鈕",
        hapticPanel: "觸感面板",
        bindFootnoteFormat: "在「滑鼠按鈕快速鍵」中指定為 %@。",
        dpiToggle: "設定指標解析度 (DPI)",
        wheelToggle: "設定滾輪行為",
        ratchetLabel: "棘輪模式",
        disengageLabel: "自由滾動門檻",
        torqueLabel: "棘輪力道",
        thumbwheelInvert: "反轉拇指滾輪方向",
        gestureHint: "較新的 MX 滑鼠本身就會將它作為按鈕 6 傳送。只有在你的滑鼠不會這樣做時才開啟。",
        fallbackName: "羅技滑鼠"
    )

    static let zhHK = LogitechMouseStrings(
        title: "羅技滑鼠",
        caption: "將羅技 MX 滑鼠的手勢按鈕、滾輪模式按鈕和觸感按鈕變成額外按鈕，設定 DPI 和滾輪，並顯示電量。",
        enableLabel: "羅技滑鼠支援",
        searching: "正在連線…",
        noDevice: "找不到羅技滑鼠。請透過 Bolt 接收器或藍牙連線。",
        asleep: "睡眠中或超出範圍",
        unsupported: "此滑鼠沒有可重新指派的按鈕。",
        conflictFormat: "%@ 正在控制此滑鼠。結束它後才可在這裏使用這些設定。",
        conflictUnknown: "另一個 App 不斷取回這些按鈕。",
        notPermitted: "macOS 拒絕存取滑鼠。請在「私隱與安全性 › 輸入監控」中允許 Vorssaint。",
        seized: "另一個 App 已獨佔控制滑鼠。",
        charging: "充電中",
        buttonsHeader: "額外按鈕",
        gestureButton: "手勢按鈕",
        modeShiftButton: "滾輪模式按鈕",
        hapticPanel: "觸感面板",
        bindFootnoteFormat: "在「滑鼠按鈕快捷鍵」中指派為 %@。",
        dpiToggle: "設定指標解像度 (DPI)",
        wheelToggle: "設定滾輪行為",
        ratchetLabel: "棘輪模式",
        disengageLabel: "自由滾動門檻",
        torqueLabel: "棘輪力度",
        thumbwheelInvert: "反轉拇指滾輪方向",
        gestureHint: "較新的 MX 滑鼠本身已會將它作為按鈕 6 傳送。只有在你的滑鼠不會這樣做時才開啟。",
        fallbackName: "羅技滑鼠"
    )

    static let uk = LogitechMouseStrings(
        title: "Миші Logitech",
        caption: "Перетворює кнопку жестів, кнопку режиму коліщатка і тактильну кнопку мишей Logitech MX на додаткові кнопки, задає DPI і коліщатко та показує заряд.",
        enableLabel: "Підтримка мишей Logitech",
        searching: "Під’єднання…",
        noDevice: "Мишу Logitech не знайдено. Під’єднайте її через приймач Bolt або Bluetooth.",
        asleep: "У режимі сну або поза зоною дії",
        unsupported: "Ця миша не має кнопок, які можна перепризначити.",
        conflictFormat: "%@ керує цією мишею. Закрийте його, щоб використовувати ці налаштування тут.",
        conflictUnknown: "Інша програма постійно забирає ці кнопки.",
        notPermitted: "macOS заборонила доступ до миші. Дозвольте Vorssaint у «Приватність і безпека › Моніторинг вводу».",
        seized: "Інша програма отримала монопольний доступ до миші.",
        charging: "Заряджається",
        buttonsHeader: "Додаткові кнопки",
        gestureButton: "Кнопка жестів",
        modeShiftButton: "Кнопка режиму коліщатка",
        hapticPanel: "Тактильна панель",
        bindFootnoteFormat: "Призначте її в «Сполученнях кнопок миші» як %@.",
        dpiToggle: "Задати роздільність вказівника (DPI)",
        wheelToggle: "Налаштувати коліщатко прокрутки",
        ratchetLabel: "Покроковий режим",
        disengageLabel: "Поріг вільного обертання",
        torqueLabel: "Сила кроків",
        thumbwheelInvert: "Зворотний напрямок бічного коліщатка",
        gestureHint: "Нові миші MX уже самі надсилають її як кнопку 6. Вмикайте, лише якщо ваша цього не робить.",
        fallbackName: "Миша Logitech"
    )
}
