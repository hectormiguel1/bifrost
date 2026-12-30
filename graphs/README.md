# Bifröst source graphs

Snapshot of [`dfca4cdb`](https://github.com/hectormiguel1/bifrost/tree/dfca4cdbcc8ca0170dc71c5ec4b5a5a763d9c036).

Download an HTML file and open it locally. Both viewers work offline.

- [Source graph](graph.html) includes all 13,670 indexed nodes and 18,570 edges in 117 files. Search by symbol or filter by source group.
- [Semantic graph](semantic.html) connects 45 concepts through 78 relationships. Select a node or arrow to see the source line behind each interpretation.

Query the snapshots from the repository root with Graphify.

```sh
graphify query "mailbox_publish mailbox_acquire" --graph graphs/graph.json
graphify query "Frame mailbox" --graph graphs/semantic.json
```

The local post-commit hook updates the working index in `graphify-out/`. These snapshots stay at the revision above until republished. Keep memories and reflections local.

See [NOTICE](NOTICE) for the viewer licenses.
