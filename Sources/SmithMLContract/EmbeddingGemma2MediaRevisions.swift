/// Pinned EmbeddingGemma 2 media encoder revisions. The Semantic Index folds each into its media digests so a
/// revision bump re-embeds only that modality, while text vectors keep their shared `vector_space_id`.
public enum EmbeddingGemma2MediaRevisions {
    public static let audioRevision = "c0fefd0ab4c1140ab35fb582ddbe51b4f93205e1"
    public static let visionRevision = "f9d567d5f36c0a98773cdba26034b8185a353834"
}
