import Foundation

/// Live submit path, slice 5b: builds the production municipal client and
/// the per-vehicle payloads from the stored profile and a user-confirmed
/// address. Pure construction: nothing here performs a network call, and no
/// code path in this file submits anything. Submission stays behind the
/// explicit send coordinator (5c) and its confirm step.
enum LiveSubmitFactory {
    /// The user-confirmed inputs for one vehicle's report.
    struct VehicleInput: Equatable {
        let journalName: String
        let description: String
        let subjectCode: String
        let street: String
        let house: String
        let jpeg: [UInt8]
        let photoSha256: String?
    }

    /// Production client from stored credentials. Refuses (input error) when
    /// any credential is blank; never falls back to a default or a test host.
    static func makeClient(profile: ReporterProfile,
                           diagnostic: ((MunicipalDiagnostic) -> Void)? = nil) throws -> URLSessionMunicipalClient {
        guard profile.hasMunicipalCredentials() else {
            throw MunicipalError.input("Municipal credentials are incomplete.")
        }
        return try URLSessionMunicipalClient(subscriptionKey: profile.municipalSubscriptionKey,
                                             username: profile.municipalUsername,
                                             password: profile.municipalPassword,
                                             diagnostic: diagnostic)
    }

    /// Contact payload from the profile. Passport mode is not part of the
    /// live path in this slice and refuses rather than guessing an id type.
    static func makeContact(profile: ReporterProfile) throws -> PyValue {
        guard !profile.passportMode else {
            throw MunicipalError.input("Passport mode is not supported for live submission.")
        }
        return try MunicipalPayloads.buildContact(MunicipalPayloads.Reporter(
            firstName: profile.first, lastName: profile.last, phone: profile.phone,
            nationalId: profile.identifier, email: profile.email))
    }

    /// One vehicle, ready for `BatchSubmitter`. The address must resolve
    /// exactly through the pinned directory, else this throws and the
    /// vehicle is not built (never a guessed address).
    static func makeVehicle(_ input: VehicleInput, profile: ReporterProfile,
                            directory: AddressDirectory) throws -> BatchVehicle {
        guard !input.jpeg.isEmpty else { throw MunicipalError.input("A photo is required.") }
        let address = try directory.resolve(street: input.street, house: input.house)
        let report = try MunicipalPayloads.buildReport(MunicipalPayloads.ReportFields(
            description: input.description, subjectCode: input.subjectCode,
            streetCode: address.streetCode, streetName: address.streetName,
            houseNumber: address.house, coordinateX: address.x, coordinateY: address.y))
        return BatchVehicle(journalName: input.journalName, contact: try makeContact(profile: profile),
                            report: report, jpeg: input.jpeg, photoSha256: input.photoSha256)
    }

    /// Whole batch or nothing: a single unbuildable vehicle fails the build
    /// before any send is offered, so the user never confirms a partial set.
    static func makeVehicles(_ inputs: [VehicleInput], profile: ReporterProfile,
                             directory: AddressDirectory) throws -> [BatchVehicle] {
        try inputs.map { try makeVehicle($0, profile: profile, directory: directory) }
    }
}
