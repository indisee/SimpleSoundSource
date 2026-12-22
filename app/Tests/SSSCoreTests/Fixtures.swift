import SSSCore

func source(
    id: UInt32,
    pid: Int32,
    owner: String,
    name: String,
    detail: String? = nil,
    label: String? = nil,
    playing: Bool = true
) -> AudioSource {
    AudioSource(
        id: id, pid: pid,
        key: SourceKey(ownerBundleID: owner, detail: detail),
        ownerName: name, ownerBundleURL: nil,
        detailLabel: label, isPlaying: playing
    )
}
