package com.yidhan.core.vault

/** The copy of the key records, in memory. It outlasts a session, as the phone's file does. */
class FakeKeyRecordStorage : KeyRecordStorage {
    var stored: String? = null

    /** The key is lost, or the Keystore keeps failing: nothing opens. */
    var isBroken = false

    /** Runs before each use, with its name: "load", "save" or "delete". */
    var before: suspend (String) -> Unit = {}

    override suspend fun load(): String? {
        before("load")
        return stored.takeUnless { isBroken }
    }

    override suspend fun save(text: String) {
        before("save")
        stored = text.takeUnless { isBroken }
    }

    override suspend fun delete() {
        before("delete")
        stored = null
    }
}
