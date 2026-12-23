import Foundation

struct NewTaskModelSource {
    let catalogs: HarnessModelCatalogStore
    let load: (HarnessKind, URL, ProviderConnection?, URL?) async -> Void
}
