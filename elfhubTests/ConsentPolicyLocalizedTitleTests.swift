//
//  ConsentPolicyLocalizedTitleTests.swift
//  elfhubTests
//
//  A button or menu title in Spanish, Hindi or German that sends, deletes,
//  buys, confirms or quits asks just as its English title does: the consent
//  rules read those titles too (only more cards, never fewer), and the
//  Apple menu's, the Dock's and loginwindow's items without a shortcut are
//  known by their Spanish and Hindi titles as well as English and German.
//

import CoreGraphics
import Testing
@testable import elfhub

struct ConsentPolicyLocalizedTitleTests {

    private static let titlesByEffect: [ConsentSensitiveEffect: [String]] = [
        .send: [
            // Spanish
            "Enviar", "Publicar", "Responder", "Responder a todos", "Reenviar", "Compartir", "Enviar mensaje",
            // Hindi
            "भेजें", "पोस्ट करें", "प्रकाशित करें", "जवाब दें", "शेयर करें", "साझा करें",
            // German
            "Senden", "Absenden", "Veröffentlichen", "Antworten", "Teilen",
        ],
        .delete: [
            "Eliminar", "Borrar", "Suprimir", "Quitar", "Descartar", "Vaciar la papelera", "Trasladar a la papelera",
            "Mover a la papelera", "Desinstalar", "No guardar", "Eliminar borrador",
            "डिलीट करें", "हटाएँ", "हटाएं", "मिटाएँ", "ट्रैश में ले जाएँ", "ट्रैश खाली करें", "अनइंस्टॉल करें", "सेव न करें",
            "Löschen", "Entfernen", "In den Papierkorb legen", "Papierkorb entleeren", "Deinstallieren", "Verwerfen", "Nicht sichern",
        ],
        .purchase: [
            "Comprar", "Comprar ahora", "Pagar", "Pagar ahora", "Finalizar compra", "Tramitar pedido", "Realizar pedido",
            "Suscribirse", "Transferir dinero",
            "खरीदें", "अभी खरीदें", "भुगतान करें", "ऑर्डर करें", "सदस्यता लें", "पैसे ट्रांसफर करें",
            "Kaufen", "Jetzt kaufen", "Bezahlen", "Zur Kasse", "Jetzt bestellen", "Abonnieren", "Überweisen",
        ],
        .submit: [
            "Confirmar", "Registrarse", "Aplicar",
            "सबमिट करें", "पुष्टि करें", "साइन अप करें", "रजिस्टर करें", "स्वीकार करें", "लागू करें",
            "Bestätigen", "Registrieren", "Akzeptieren", "Zustimmen", "Anwenden",
        ],
        .closeOrQuit: [
            "Salir", "Salir de Notas", "Cerrar", "Cerrar sesión", "Cerrar la sesión de Sam…", "Apagar equipo…", "Reiniciar…",
            "Reposo", "Forzar salida…", "Bloquear pantalla",
            "बंद करें", "बाहर निकलें", "लॉग आउट करें", "साइन आउट करें", "शट डाउन करें", "रीस्टार्ट करें", "स्क्रीन लॉक करें",
            "Beenden", "Schließen", "Abmelden", "Ausschalten", "Neustart", "Ruhezustand", "Sofort beenden", "Bildschirm sperren",
        ],
    ]

    @Test func spanishHindiAndGermanTitlesHaveTheirEffect() {
        for (effect, titles) in Self.titlesByEffect {
            for title in titles {
                #expect(ConsentPolicy.sensitiveEffect(forTargetText: title) == effect, "\(title)")
            }
        }
    }

    /// Accents and case are folded: a title written without its accents, or in capitals, is read the same.
    @Test func accentsAndCaseAreFolded() {
        #expect(ConsentPolicy.sensitiveEffect(forTargetText: "CERRAR SESION") == .closeOrQuit)
        #expect(ConsentPolicy.sensitiveEffect(forTargetText: "loschen") == .delete)
        #expect(ConsentPolicy.sensitiveEffect(forTargetText: "VERÖFFENTLICHEN") == .send)
    }

    /// Whole words only: a longer word that starts or ends with one isn't it.
    @Test func onlyWholeWordsMatch() {
        // "Enviado" (sent), "Compartido" (shared), "Pagado" (paid), "Reiniciado" (restarted): states, not commands.
        for title in ["Enviado", "Compartido conmigo", "Pagado", "Reiniciado", "Cerrado", "भेजेंगे", "हटाया गया"] {
            #expect(ConsentPolicy.sensitiveEffect(forTargetText: title) == nil, "\(title)")
        }
    }

    /// Leaving full screen isn't quitting, in any of these languages.
    @Test func leavingFullScreenIsNotQuitting() {
        for title in ["Salir de pantalla completa", "Vollbildmodus beenden", "पूर्ण स्क्रीन से बाहर निकलें", "फ़ुल स्क्रीन से बाहर निकलें"] {
            #expect(ConsentPolicy.sensitiveEffect(forTargetText: title) == nil, "\(title)")
        }
    }

    /// Ordinary buttons in Spanish and Hindi ask nothing: save, open, next, search, copy, edit, cancel, OK.
    @Test func ordinarySpanishAndHindiTitlesAreNotFlagged() {
        let ordinaryTitles = [
            "Guardar", "Abrir", "Siguiente", "Atrás", "Buscar", "Copiar", "Pegar", "Editar", "Cancelar", "Aceptar", "Listo",
            "Nuevo mensaje", "Mostrar más", "Ver pedido", "Añadir", "Configuración", "Ayuda", "Continuar",
            "सेव करें", "खोलें", "आगे", "वापस", "खोजें", "कॉपी करें", "पेस्ट करें", "बदलें", "रद्द करें", "ठीक है", "हो गया",
            "छोड़ें", "जारी रखें", "मदद", "जोड़ें", "और दिखाएँ",
        ]
        for title in ordinaryTitles {
            #expect(ConsentPolicy.sensitiveEffect(forTargetText: title) == nil, "\(title)")
        }
    }

    /// English titles keep the effect they had: another language's word in the same title never changes it.
    @Test func anEnglishMatchStillDecides() {
        #expect(ConsentPolicy.sensitiveEffect(forTargetText: "Delete and Enviar") == .delete)
        #expect(ConsentPolicy.sensitiveEffect(forTargetText: "Confirm · Eliminar") == .submit)
    }

    /// A Spanish delete button asks like an English one: the user's words don't name it.
    @Test func aSpanishDeleteButtonAsks() {
        let decision = ConsentPolicy.evaluate(ScreenActionConsentContext(
            action: .click(screenshotPixel: CGPoint(x: 120, y: 110), label: nil, screenNumber: nil),
            targetElementFacts: AccessibilityElementFacts(
                frameInCoreGraphicsGlobalCoordinates: CGRect(x: 100, y: 100, width: 80, height: 24),
                role: "AXButton",
                subrole: nil,
                title: "Eliminar",
                isSecureTextField: false,
                isDefaultButton: false,
                owningApplicationBundleIdentifier: "com.example.app"
            ),
            frontmostApplicationBundleIdentifier: "com.example.app",
            isTargetApplicationPrivacyBlocked: false,
            userUtterance: "open the second file"
        ))
        guard case .requiresExplicitConfirmation = decision else {
            Issue.record("A click on “Eliminar” should ask: \(decision)")
            return
        }
    }
}
