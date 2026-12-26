package com.yidhan.core.sync

import com.yidhan.core.sync.SchemaCompatibility.DatabaseBehind
import com.yidhan.core.sync.SchemaCompatibility.Ok
import com.yidhan.core.sync.SchemaCompatibility.Unknown
import com.yidhan.core.sync.SchemaVersionRead.Refused
import com.yidhan.core.sync.SchemaVersionRead.Version
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** `src/services/schemaVersion.test.ts`. The web's names are kept where the case is the same. */
class SchemaGuardTest {
    private fun classify(read: SchemaVersionRead, required: Int = 1) = SchemaGuard.classify(read, required)

    // Where it must not block

    @Test
    fun `fails open when there is no answer`() = assertEquals(Unknown, classify(SchemaVersionRead.Nothing, 2))

    @Test
    fun `fails open when the query errors`() {
        assertEquals(Unknown, classify(Refused("08006", "connection failure"), 2))
        assertEquals(Unknown, classify(Refused(null, "Could not find the table 'public.notes' in the schema cache")))
        assertEquals(Unknown, classify(Refused(null, "schema_version: permission denied")))
    }

    @Test
    fun `does not block a build that requires nothing, even with no table`() =
        assertEquals(Ok(0), classify(Refused("42P01", "relation \"schema_version\" does not exist"), 0))

    @Test
    fun `allows writes when the database is at the required level or ahead`() {
        assertEquals(Ok(3), classify(Version(3), 3))
        assertEquals(Ok(4), classify(Version(4), 3))
    }

    // Where it must

    @Test
    fun `this build needs the table of the key records`() = assertEquals(2, SchemaGuard.REQUIRED_VERSION)

    @Test
    fun `refuses writes when the client is ahead of the database`() =
        assertEquals(DatabaseBehind(2, 3), classify(Version(2), 3))

    @Test
    fun `treats a missing table as version 0, which is a real answer`() {
        for (code in listOf("42P01", "42703", "PGRST205")) assertEquals(DatabaseBehind(0, 1), classify(Refused(code, null)), code)
    }

    @Test
    fun `recognises PostgREST reporting the table through its message`() =
        assertEquals(DatabaseBehind(0, 1), classify(Refused(null, "Could not find the table 'public.schema_version' in the schema cache")))

    @Test
    fun `the gate starts open and closes only on a definite mismatch`() {
        val gate = SchemaGate()
        assertFalse(gate.blocksWrites)
        gate.compatibility = SchemaGuard.classify(Version(SchemaGuard.REQUIRED_VERSION))
        assertFalse(gate.blocksWrites)
        gate.compatibility = SchemaGuard.classify(Version(SchemaGuard.REQUIRED_VERSION - 1))
        assertTrue(gate.blocksWrites)
        gate.compatibility = SchemaGuard.classify(SchemaVersionRead.Nothing)
        assertFalse(gate.blocksWrites)
    }
}
