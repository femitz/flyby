import CoreServices
import Foundation
import SwiftUI
import Testing
@testable import Flyby

@Suite struct BrandAndPermissionsTests {
    @Test func brandPostScriptNamesMatchBundledWeights() {
        #expect(Brand.postScriptName(mono: false, weight: .regular) == "Geist-Regular")
        #expect(Brand.postScriptName(mono: false, weight: .medium) == "Geist-Medium")
        #expect(Brand.postScriptName(mono: false, weight: .semibold) == "Geist-SemiBold")
        #expect(Brand.postScriptName(mono: false, weight: .bold) == "Geist-SemiBold")
        #expect(Brand.postScriptName(mono: true, weight: .regular) == "GeistMono-Regular")
        #expect(Brand.postScriptName(mono: true, weight: .medium) == "GeistMono-Medium")
        #expect(Brand.postScriptName(mono: true, weight: .semibold) == "GeistMono-SemiBold")
    }

    @Test func automationStatusMapsSilently() {
        #expect(PermissionsDiagnostics.mapAutomationStatus(noErr) == .granted)
        #expect(PermissionsDiagnostics.mapAutomationStatus(-1743) == .denied)
        #expect(PermissionsDiagnostics.mapAutomationStatus(-1744) == .onDemand)
        #expect(PermissionsDiagnostics.mapAutomationStatus(-600) == .onDemand)
    }

    @Test func permissionLabelsAndStatesAreLocalized() {
        Language.$override.withValue(.ptBR) {
            #expect(L10n.permissions == "Permissões")
            #expect(L10n.permissionName(.accessibility) == "Acessibilidade")
            #expect(L10n.permissionName(.audioCapture) == "Áudio do sistema")
            #expect(L10n.permissionState(.granted) == "Permitido")
            #expect(L10n.permissionState(.denied) == "Bloqueado")
            #expect(L10n.permissionState(.onDemand) == "Sob demanda")
        }
        Language.$override.withValue(.en) {
            #expect(L10n.permissions == "Permissions")
            #expect(L10n.permissionName(.accessibility) == "Accessibility")
            #expect(L10n.permissionName(.audioCapture) == "System audio")
            #expect(L10n.permissionState(.granted) == "Allowed")
            #expect(L10n.permissionState(.denied) == "Blocked")
            #expect(L10n.permissionState(.onDemand) == "On demand")
        }
    }

    @Test func everyPermissionSaysWhatItIsForInBothLanguages() {
        for permission in FlybyPermission.allCases {
            let portuguese = Language.$override.withValue(.ptBR) { L10n.permissionPurpose(permission) }
            let english = Language.$override.withValue(.en) { L10n.permissionPurpose(permission) }
            #expect(!portuguese.isEmpty && !english.isEmpty && portuguese != english)
        }
    }
}
