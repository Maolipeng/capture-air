(function () {
  var EN = {
    pageTitle: 'Capture Air — Open-Source macOS Screenshot, Scrolling Capture & Recording',
    pageDesc: 'Capture Air is a native, open-source macOS menu-bar app for cross-display screenshots, scrolling capture, screen recording, on-device OCR, and evidence archiving and verification.',
    navShowcase: 'Preview',
    navFeatures: 'Features',
    navScenarios: 'Workflows',
    navSpecs: 'Privacy & Shortcuts',
    navDownload: 'Download',
    themeToggle: 'Switch light or dark appearance',
    learnScreenshots: 'How to capture and annotate',
    learnCrossDisplay: 'How to capture across displays',
    learnScrolling: 'How to capture a scrolling page',
    learnRecording: 'How to record a demo and capture steps',
    learnOCR: 'How to copy and translate text',
    learnPinMirror: 'How to pin and mirror your screen',
    learnKits: 'How to organize and hand off a project',
    learnEvidence: 'How to archive and verify evidence',
    learnActions: 'How to build a Super Action',
    learnDesign: 'How to review a UI against a design',
    designReviewTitle: 'Design comparison and UI review',
    designReviewDesc: 'Overlay the design on the implemented UI, measure spacing and colors, and send an annotated screenshot to the developer.',
    featureBack: 'All features',
    featurePreview: 'Try the interactive preview',
    featureSteps: 'How to use it',
    featureResult: 'What you get',
    featureRelated: 'Related features',
    brandName: 'Capture Air',
    brandSub: '拾屏',
    heroBadgePrefix: 'Native Open-Source macOS · Apple Silicon DMG ',
    heroBadgeSuffix: ' · Apple Silicon & Intel',
    heroTitle: 'One native app for <em>every</em> Mac screenshot & recording',
    heroLead: 'Stop juggling five paid utilities. Press <kbd class="kbd kbd--inline">⌥⇧A</kbd> for 16 zero-jitter annotation tools, cross-display mixed-DPI stitching, one-click auto-scroll capture, demo recording with webcam PiP & auto-zoom, offline OCR/translate, and Project Material Kits.',
    archArm: 'Apple Silicon (M-series)',
    archUni: 'Universal (M + Intel)',
    ctaGithub: 'View on GitHub',
    metaFree: 'Free & MIT Open Source',
    metaZero: 'Zero External Dependencies',
    metaLocal: '100% Local-First',
    metaOS: 'macOS 14.0+ Native',
    mode1: '16 Tools & Beautify',
    mode2: 'Cross-Display Stitch',
    mode3: 'Auto-Scroll Capture',
    mode4: 'Demo Video & GIF',
    mode5: 'OCR, Pin & Kits',
    mbFinder: 'Finder',
    mbFile: 'File',
    mbEdit: 'Edit',
    mbView: 'View',
    mbReady: 'Capture Air Ready · ⌥⇧A',
    beautifyLabel: 'Click to preview live gradient canvas:',
    mockTitle: 'Q4 Growth Review · Instant Export',
    mockRow1Label: 'Core Conversion',
    mockRow2Label: 'Client Email (Gaussian Blur)',
    mockRow3Label: 'Non-Destructive Layer',
    mockRow3Val: 'Drag handles / Delete',
    mockCallout: 'Callout · Key Alignment',
    toolDockLeft: 'All <strong>16 tools</strong> visible at once in a zero-jitter layout',
    toolDockRight: 'Fixed 2-row dock · Non-destructive',
    crossMon1: 'Built-in Retina · 2× DPI',
    crossMon2: 'External Monitor · 1× / 4K',
    crossBadge: 'Drag across 2 displays · Auto mixed-DPI stitch',
    crossH3: 'Freeze every display at once — drag straight across monitors',
    crossP: 'Break past macOS single-display limits: press <kbd class="kbd kbd--inline">⌥⇧A</kbd> to freeze all connected monitors in parallel, capture directly on any secondary screen, or drag across bezels into one crisp stitched image.',
    crossB1: 'Automatically aligns 2× Retina and 1× external displays without distortion',
    crossB2: 'Copies to clipboard, collects into active Project Kit, and opens in Editor',
    crossB3: 'Works seamlessly with cross-display silent OCR and offline translation',
    scrollF1: 'Frame 1 · Sticky top navbar stripped automatically',
    scrollF2: 'Frame 2 · Pixel-exact sparse alignment stitch',
    scrollF3: 'Frame 3 · Auto-stops at bottom & opens 1:1',
    scrollHud1: 'Auto-Scrolling · 12 frames',
    scrollHud2: 'Pause / Takeover',
    scrollHud3: 'Live Long Preview',
    scrollHud4: 'Finish',
    scrollH3: 'Capture long webpages, docs & threads with one click',
    scrollP: 'Frame any scrollable region and hit Auto-Scroll — closed-loop step control adapts to each app and stops automatically at the bottom. Scroll manually up or down anytime with fast-scroll bridging and a live side preview.',
    scrollB1: 'Strips sticky navbars and fixed footers to eliminate ghosting',
    scrollB2: 'Live scrollable long-image preview stays outside your capture area with Seam Inspect',
    scrollB3: 'Opens at crisp fit-width zoom so long screenshots stay readable',
    recF1: 'System Audio + Mic (macOS 15+) auto-mixed to universal stereo MP4',
    recF2: 'Circular Webcam PiP + Click Auto-Zoom + Keystroke Overlay',
    recF3: 'Press ⌥⇧M while recording to auto-generate Markdown step guides',
    recHudSys: 'Audio On',
    recHudMic: 'Mic On',
    recHudTrail: 'Cam + Trail',
    recHudMark: 'Step +1',
    recHudStop: 'Stop',
    recH3: 'Polished product demos & crisp GIFs — ready in seconds',
    recP: 'Powered by native ScreenCaptureKit hardware encoding with single-window isolation, circular webcam PiP, live GPU preview for Click Auto-Zoom (with per-click editing), gradient video canvas, and mid-clip cuts.',
    recB1: 'Single-window recording keeps incoming notifications out of frame',
    recB2: 'Edit/toggle individual click zoom points & skip mid-clip pauses live',
    recB3: 'Press ⌘C to paste MP4/GIF directly into Slack, Discord, or Linear',
    wfF1: 'On-Device Vision OCR + Apple Offline Translate (macOS 15+)',
    wfF1Idx: 'Text / Code / Table',
    wfF2: 'Floating Clipboard (⌥⇧V) + Ghost-Mode Pins + Auto-Spacing Ruler',
    wfF2Idx: 'Skips Passwords',
    wfF3: 'Project Kits: Auto-Collect → Rename → README + ZIP',
    wfF3Idx: 'One-Click Bundle',
    wfH3: 'From instant OCR & pins to full project asset delivery',
    wfP: 'More than scattered screenshots on your desktop. Extract text silently, pin translucent reference mockups with click-through Ghost Mode, reopen past screenshots with live vector layers, or export complete Project Kits as ZIP + Markdown.',
    wfB1: 'On-device Apple Vision OCR preserves code indentation & Markdown tables',
    wfB2: 'Floating clipboard double-click auto-paste skips 1Password & concealed items',
    wfB3: 'Non-destructive history lets you reopen & tweak annotations anytime',
    stageCapLeft: '<strong>Tip</strong>: Click tabs above or press keys <kbd class="kbd">1</kbd>–<kbd class="kbd">5</kbd> to explore workflows',
    stageCapRight: 'Native Light & Dark Mode · EN / 中文',
    featHeadH2: 'Capture, annotate, record, and organize',
    featHeadP: 'Pick a task to see how to do it in Capture Air and what you will get at the end.',
    f1Title: '16 Non-Destructive Tools & History Re-Editing',
    f1Desc: 'Crop and annotate after capture. Drag the bottom crop edge to trim excess content from a scrolling capture. Use 16 annotation tools, double-click text to edit it, and reopen annotated screenshots from History.',
    f1L1: 'Line / Ellipse / Callout / Review Stamps',
    f1L2: 'Gaussian Blur / Pixelate / Smart Secret Redact',
    f1L3: '2× Loupe / Spotlight / Non-Destructive History',
    f2Title: 'Cross-Display Freeze & Mixed-DPI Stitch',
    f2Desc: 'Freeze every connected display simultaneously, capture directly on external monitors, or drag across screen borders with automatic 2× Retina & 1× DPI stitching.',
    f2L1: 'Direct capture on any monitor',
    f2L2: 'Auto mixed-DPI stitching',
    f3Title: 'One-Click Auto-Scroll Long Capture',
    f3Desc: 'Adaptive closed-loop Auto-Scroll plus bidirectional manual scroll & fast-scroll bridging, with automatic sticky header/footer stripping and a live long-image preview.',
    f3L1: 'Adaptive auto-scroll · stops at bottom',
    f3L2: 'Live long preview & Seam Inspect',
    f4Title: 'Light-Demo Video Studio & GIF',
    f4Desc: 'Single-window isolated MP4/GIF, circular Webcam PiP, privacy-safe Keystroke Overlay, dual-audio stereo mix, plus live GPU Click Auto-Zoom, gradient canvas & mid-clip cuts.',
    f4L1: 'Per-click zoom editing + live preview',
    f4L2: 'Auto-hide desktop icons safely',
    f5Title: 'Offline OCR & On-Device Translation',
    f5Desc: 'Silent box-select OCR straight to clipboard with Code Indent and Markdown/TSV table formatting, plus zero-cloud macOS 15+ Apple offline translation.',
    f5L1: 'Automatic QR & barcode detection',
    f5L2: 'Zero cloud data upload',
    f6Title: 'Floating Clipboard, Pins & Auto-Spacing',
    f6Desc: 'Press ⌥⇧V for a resizable floating clipboard with password exclusion; pin 1:1 Retina overlays with Ghost Mode; hover to auto-measure 4-way pixel spacing like Shottr.',
    f6L1: 'Stacked 4-card Quick Overlay',
    f6L2: 'Shottr-style 4-way edge ruler',
    f7Title: 'Project Material Kits: From Capture to Delivery',
    f7Desc: 'Preparing a launch deck, bug report, or tutorial? Activate a Project Kit so every screenshot, scroll capture, and recording auto-collects, renames sequentially, and exports as a clean folder, ZIP, and README.md manifest.',
    f7L1: '4 customizable naming presets',
    f7L2: 'Auto-generated Markdown manifest',
    f7L3: 'Protected from history auto-pruning',
    evidenceTitle: 'Archive originals and verify them independently',
    evidenceDesc: 'Open Library → Evidence to archive screenshots, recordings, or local files with a SHA-256 manifest. Request an RFC 3161 timestamp from a configured mainland China service or a built-in international provider.',
    evidenceAuto: 'Optional automatic timestamping for unedited screenshots and completed recordings',
    evidenceExport: 'Export originals, timestamp receipts, a Chinese verification guide, and an evidence index',
    evidenceVerify: 'Recipients can verify the archive independently with OpenSSL',
    evidenceGuide: 'Read the verification guide',
    automationTitle: 'Chain routine tasks with Super Actions',
    automationDesc: 'Pass images or recognized text to a configured macOS shortcut or a local script, then use its output in the next step. Retry preserves completed steps for the same workflow and input.',
    scenHeadH2: 'Built for everyday communication, writing, engineering & design',
    scenHeadP: 'Shortens common visual workflows down to two or three muscle-memory keystrokes without breaking focus.',
    s1Num: '01 / Daily Collaboration',
    s1H3: 'Annotate, blur secrets & drag straight to chat',
    s1P: 'Add arrows, callouts, ✓/✕ review stamps, and Gaussian blur in seconds, then drag directly from the bottom-right stacked Quick Overlay into Slack, Mail, or Finder.',
    s1Flow: '⌥⇧A Capture → Annotate / Blur → Drag to Send',
    s2Num: '02 / Reading & Research',
    s2H3: 'Long webpages, locked PDFs & offline translation',
    s2P: 'Stitch full articles with Auto-Scroll or press ⌥⇧O to silently copy text from images and tables — translate locally on macOS 15+ without sending text to the cloud.',
    s2Flow: 'Auto-Scroll / ⌥⇧O Silent OCR → Offline Translate → Pin',
    s3Num: '03 / Demos & Documentation',
    s3H3: 'Auto-zoom demos, step guides & Project Kits',
    s3P: 'Record narrated walkthroughs with Webcam PiP, Click Auto-Zoom, and ⌥⇧M step markers — then export a numbered ZIP + Markdown kit in one click.',
    s3Flow: 'Activate Kit → Auto-Zoom Demo + ⌥⇧M Steps → Export ZIP',
    s4Num: '04 / Engineering & Design QA',
    s4H3: 'Auto-spacing ruler, PSD diff & screen whiteboard',
    s4P: 'Inspect exact 4-way pixel spacing on hover, pick HEX/RGB colors, run 4-mode PNG/PSD visual diffs, draw over any app with the transparent whiteboard, or chain Super Actions.',
    s4Flow: 'Color / Auto-Spacing / PSD Diff / Whiteboard / Super Actions',
    specsHeadH2: 'Local-first privacy & effortless muscle memory',
    specsHeadP: 'Screenshots, recordings, and evidence originals stay on your Mac by default. AI and timestamp services are optional.',
    specLeftH3: 'Privacy & Architecture',
    sp1L: 'Optional online services',
    sp1V: 'AI sends approved content. Direct timestamping sends the manifest hash and required issuance fields.',
    sp2L: 'DMG Download Size',
    sp2Universal: 'Universal',
    sp3L: 'OCR & Translation',
    sp3V: 'Apple Vision On-Device OCR + Offline Translate (macOS 15+)',
    sp4L: 'Audio & Camera',
    sp4V: 'macOS 14+ System Audio & Webcam PiP · macOS 15+ Mic Stereo Mix',
    sp5L: 'Credential Protection',
    sp5V: 'Auto-skips concealed clipboard items & recognizable secrets (API keys / JWTs / private keys)',
    sp6L: 'Open-Source License',
    sp6V: 'MIT License · 100% transparent source code',
    specRightH3: 'Default Global Shortcuts (Modifiers & Keys Customizable)',
    sk1: 'Area / Cross-Display Capture (Space: Window · Return: Copy)',
    sk2: 'Window / Full Screen / Reuse Last Selection',
    sk3: 'Scrolling Long Capture (Auto-Scroll)',
    sk4: 'Silent Area OCR to Clipboard',
    sk5: 'Floating Clipboard / Pin Clipboard Image',
    sk6: 'Screen Whiteboard / Recording Step Marker',
    dlH2: 'Download Capture Air and make every capture effortless',
    dlP: 'Choose Apple Silicon for an M-series Mac or Universal for an Intel Mac. Open the DMG or extract the ZIP, then drag Capture Air into Applications. If macOS blocks the first launch, check System Settings → Privacy & Security.',
    dlZip: 'Download ZIP Archive',
    dlPackaging: 'DMGs use LZMA compression. ZIP archives are also available for both architectures.',
    dlReq: 'Requires macOS 14.0 Sonoma or later',
    dlRelease: 'v0.5.0 release notes',
    dlChecksum: 'SHA-256 checksums',
    dlAll: 'All releases →',
    footerText: 'Capture Air (拾屏) · Native Open-Source macOS Visual Suite',
    footerIssues: 'Feedback & Issues'
  };

  var TOOL_EN = [
    ['Select', 'Select & Move', 'Click any annotation in preview to drag, resize handles, recolor, or press Delete.'],
    ['Arrow', 'Arrow', 'Per-tool color memory with crisp vector arrowheads and endpoint drag handles.'],
    ['Line', 'Line', 'Draw clean divider and pointer lines; hold Shift to snap 0° / 45° / 90°.'],
    ['Rect', 'Rectangle', 'Rounded highlight frames with 8 quick colors and 3 visual stroke weights.'],
    ['Ellipse', 'Ellipse / Circle', 'Circle buttons or KPIs cleanly; hold Shift to lock a perfect circle.'],
    ['Brush', 'Freehand', 'Smooth freehand drawing with independent glacial-blue default color memory.'],
    ['Highlight', 'Highlighter', 'Translucent highlighter marker that emphasizes text without obscuring it.'],
    ['Text', 'Text', 'Click anywhere to type; double-click anytime to edit inline with S / M / L sizes.'],
    ['Callout', 'Callout', 'Rounded pill label with subtle shadow that stays legible over busy UIs.'],
    ['Steps', 'Counter', 'Auto-incrementing ① ② ③ step badges for clear tutorials and walkthroughs.'],
    ['Stamp', 'Review Stamp', 'One-click ✓ Approve, ✕ Reject, ★ Highlight, and ? Question review stamps.'],
    ['Loupe', '2× Loupe', 'Draggable 2× circular magnifying glass with adjustable rim radius handle.'],
    ['Spotlight', 'Spotlight', 'Highlight a key region while softly dimming the rest of the screenshot.'],
    ['Blur', 'Gaussian Blur', 'Smooth GPU-cached Gaussian blur; switch Blur ↔ Pixelate ↔ Solid in 1 click.'],
    ['Pixelate', 'Pixelate', 'Classic mosaic pixelation to conceal emails, phones, and private data.'],
    ['Solid', 'Solid Redact', 'Opaque redaction bars paired with local smart secret/API-key detection.']
  ];

  var zhCache = {};
  var htmlKeys = { heroTitle: true, heroLead: true, toolDockLeft: true, crossP: true, stageCapLeft: true };
  var pageTranslations = document.getElementById('page-translations');
  var english = Object.assign({}, EN, pageTranslations ? JSON.parse(pageTranslations.textContent) : {});
  var langFromURL = /[?&]lang=(en|zh)(?:&|$)/i.exec(window.location.search);

  function detectInitialLang() {
    if (langFromURL) return langFromURL[1].toLowerCase();
    try {
      var saved = localStorage.getItem('ca-lang');
      if (saved === 'en' || saved === 'zh') return saved;
    } catch (e) {}
    var nav = (navigator.language || 'zh').toLowerCase();
    return nav.indexOf('zh') === 0 ? 'zh' : 'en';
  }

  var currentLang = 'zh';
  var zhTools = [];

  function cacheOriginalChinese() {
    zhCache.pageTitle = document.title;
    var descEl = document.querySelector('meta[name="description"]');
    zhCache.pageDesc = descEl ? descEl.getAttribute('content') || '' : '';

    document.querySelectorAll('[data-i18n]').forEach(function (el) {
      var key = el.getAttribute('data-i18n');
      if (key && !(key in zhCache)) {
        zhCache[key] = htmlKeys[key] ? el.innerHTML : el.textContent;
      }
    });

    var toolBtns = Array.prototype.slice.call(document.querySelectorAll('[data-tool-name]'));
    zhTools = toolBtns.map(function (btn) {
      return [
        btn.textContent,
        btn.getAttribute('data-tool-name') || '',
        btn.getAttribute('data-tool-desc') || ''
      ];
    });
  }

  function applyLanguage(lang) {
    currentLang = lang === 'en' ? 'en' : 'zh';
    document.documentElement.lang = currentLang === 'en' ? 'en' : 'zh-CN';
    document.documentElement.setAttribute('data-lang', currentLang);

    var dict = currentLang === 'en' ? english : zhCache;
    document.title = dict.pageTitle || zhCache.pageTitle;
    var evidenceGuide = document.querySelector('[data-evidence-guide]');
    if (evidenceGuide) {
      evidenceGuide.href = 'https://github.com/Maolipeng/capture-air/blob/main/' +
        (currentLang === 'en' ? 'README.md#evidence--verification' : 'README.zh-CN.md#存证与核验');
    }
    var descEl = document.querySelector('meta[name="description"]');
    if (descEl && dict.pageDesc) descEl.setAttribute('content', dict.pageDesc);

    document.querySelectorAll('[data-i18n]').forEach(function (el) {
      var key = el.getAttribute('data-i18n');
      if (!key || !(key in dict)) return;
      if (htmlKeys[key]) {
        el.innerHTML = dict[key];
      } else {
        el.textContent = dict[key];
      }
    });

    // Update 16 tool buttons + active tool description note
    var toolBtns = Array.prototype.slice.call(document.querySelectorAll('[data-tool-name]'));
    var toolNote = document.getElementById('tool-preview-note');
    toolBtns.forEach(function (btn, idx) {
      var entry = currentLang === 'en' ? TOOL_EN[idx] : zhTools[idx];
      if (!entry) return;
      btn.textContent = entry[0];
      btn.setAttribute('data-tool-name', entry[1]);
      btn.setAttribute('data-tool-desc', entry[2]);
      if (btn.getAttribute('aria-pressed') === 'true' && toolNote) {
        var sep = currentLang === 'en' ? ': ' : '：';
        toolNote.innerHTML = '<strong>' + entry[1] + '</strong>' + sep + entry[2];
      }
    });

    // Update download button prefixes & arch short labels
    if (typeof window.__caRenderDownloads === 'function') {
      window.__caRenderDownloads(currentLang);
    }

    var toggle = document.getElementById('lang-toggle');
    if (toggle) {
      toggle.textContent = currentLang === 'en' ? '中文' : 'EN';
      toggle.setAttribute('aria-label', currentLang === 'en' ? '切换到简体中文' : 'Switch to English');
      toggle.setAttribute('title', currentLang === 'en' ? '切换到简体中文' : 'Switch to English');
    }
    var themeToggle = document.getElementById('theme-toggle');
    if (themeToggle) {
      var themeLabel = currentLang === 'en' ? EN.themeToggle : '切换浅色 / 暗黑模式';
      themeToggle.setAttribute('aria-label', themeLabel);
      themeToggle.setAttribute('title', themeLabel);
    }
  }

  function saveLanguage(lang) {
    try { localStorage.setItem('ca-lang', lang); } catch (e) {}
  }

  window.__caGetLang = function () { return currentLang; };

  cacheOriginalChinese();
  applyLanguage(detectInitialLang());
  if (langFromURL) saveLanguage(currentLang);

  var toggleBtn = document.getElementById('lang-toggle');
  if (toggleBtn) {
    toggleBtn.addEventListener('click', function () {
      var next = currentLang === 'en' ? 'zh' : 'en';
      saveLanguage(next);
      if (langFromURL) {
        var url = new URL(window.location.href);
        url.searchParams.set('lang', next);
        window.history.replaceState(window.history.state, '', url);
      }
      applyLanguage(next);
    });
  }
})();
