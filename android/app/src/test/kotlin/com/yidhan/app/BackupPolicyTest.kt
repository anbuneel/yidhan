package com.yidhan.app

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import kotlin.test.Test
import kotlin.test.assertEquals
import org.w3c.dom.Element

/**
 * Android must not copy the app's files, which hold the login session, to a Google backup or
 * a new phone. Unit tests run in the module's folder, so the paths are relative to it.
 */
class BackupPolicyTest {
    private val domains = listOf(
        "root", "file", "database", "sharedpref", "external",
        "device_root", "device_file", "device_database", "device_sharedpref",
    )

    private fun parse(path: String): Element =
        DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(File("src/main", path)).documentElement

    private fun Element.children(tag: String): List<Element> {
        val nodes = getElementsByTagName(tag)
        return List(nodes.length) { nodes.item(it) as Element }
    }

    private fun assertExcludesEverything(rules: Element) {
        assertEquals(0, rules.children("include").size, "${rules.tagName} must include nothing")
        assertEquals(
            domains.map { it to "." },
            rules.children("exclude").map { it.getAttribute("domain") to it.getAttribute("path") },
            rules.tagName,
        )
    }

    @Test
    fun `backup is off and the manifest names both rule files`() {
        val application = parse("AndroidManifest.xml").children("application").single()
        assertEquals("false", application.getAttribute("android:allowBackup"))
        assertEquals("@xml/data_extraction_rules", application.getAttribute("android:dataExtractionRules"))
        assertEquals("@xml/backup_rules", application.getAttribute("android:fullBackupContent"))
    }

    @Test
    fun `no file goes to a backup or to another device`() {
        val rules = parse("res/xml/data_extraction_rules.xml")
        assertExcludesEverything(rules.children("cloud-backup").single())
        assertExcludesEverything(rules.children("device-transfer").single())
        assertExcludesEverything(parse("res/xml/backup_rules.xml"))
    }
}
