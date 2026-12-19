package com.moqserver.studio

import com.moqserver.studio.data.AISettings
import com.moqserver.studio.data.OpenAISettings
import io.github.maniramezan.kmpcomponents.ProviderConfigurationError
import io.github.maniramezan.kmpcomponents.ProviderConfigurationField
import io.github.maniramezan.kmpcomponents.isValid
import io.github.maniramezan.kmpcomponents.validate
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class ProviderConfigurationMappingTest {
	@Test
	fun `shared provider forms preserve all settings on a round trip`() {
		val settings = AISettings(openai = OpenAISettings(apiKey = "saved-secret"))
		for (provider in AIProviderTab.entries) {
			assertEquals(settings, settings.withProviderConfiguration(provider, provider.configuration(settings)))
		}
	}

	@Test
	fun `editing one provider preserves other providers and preferences`() {
		val settings = AISettings(openai = OpenAISettings(apiKey = "saved-secret"))
		val draft = AIProviderTab.ANTHROPIC.configuration(settings).copy(apiKey = "draft-secret", model = "draft-model")
		val updated = settings.withProviderConfiguration(AIProviderTab.ANTHROPIC, draft)

		assertEquals("draft-secret", updated.anthropic.apiKey)
		assertEquals("draft-model", updated.anthropic.defaultModel)
		assertEquals(settings.copy(anthropic = updated.anthropic), updated)
		assertFalse(draft.toString().contains("draft-secret"))
	}

	@Test
	fun `shared validation permits local providers without keys and rejects malformed URLs`() {
		val settings = AISettings()
		val ollama = AIProviderTab.OLLAMA
		assertTrue(ollama.configuration(settings).isValid(ollama.configurationMode()))
		assertFalse(AIProviderTab.OPENAI.configuration(settings).isValid(AIProviderTab.OPENAI.configurationMode()))
		assertFalse(ollama.configuration(settings).copy(baseUrl = "invalid").isValid(ollama.configurationMode()))
	}

	@Test
	fun `hosted providers require a key but never a provider name`() {
		val settings = AISettings()
		for (provider in AIProviderTab.entries - AIProviderTab.OLLAMA) {
			val errors = provider.configuration(settings).copy(providerName = "").validate(provider.configurationMode())
			assertEquals(mapOf(ProviderConfigurationField.API_KEY to ProviderConfigurationError.REQUIRED), errors)
		}
	}

	@Test
	fun `a hidden key is not validated and survives the mapping round trip`() {
		val settings = AISettings(openai = OpenAISettings(apiKey = "saved-secret"))
		val mode = AIProviderTab.OLLAMA.configurationMode()
		val blankKey = AIProviderTab.OLLAMA.configuration(settings)
		val storedKey = blankKey.copy(apiKey = "stored-secret")

		assertEquals("", blankKey.apiKey)
		assertTrue(blankKey.validate(mode).isEmpty())
		assertTrue(storedKey.validate(mode).isEmpty())
		assertEquals(settings, settings.withProviderConfiguration(AIProviderTab.OLLAMA, storedKey))
		val roundTripped = settings.withProviderConfiguration(AIProviderTab.OLLAMA, blankKey)
		assertEquals(blankKey, AIProviderTab.OLLAMA.configuration(roundTripped))
		assertFalse(storedKey.toString().contains("stored-secret"))
	}

	@Test
	fun `field errors show for an invalid URL or model but never for a blank key alone`() {
		val settings = AISettings()
		val openai = AIProviderTab.OPENAI
		val hosted = openai.configuration(settings)
		val hostedMode = openai.configurationMode()

		assertFalse(hosted.showsFieldErrors(hostedMode))
		assertFalse(hosted.copy(apiKey = "typed-secret").showsFieldErrors(hostedMode))
		assertTrue(hosted.copy(baseUrl = "invalid").showsFieldErrors(hostedMode))
		assertTrue(hosted.copy(model = "").showsFieldErrors(hostedMode))
		assertTrue(hosted.copy(apiKey = "typed-secret", model = "").showsFieldErrors(hostedMode))

		val ollama = AIProviderTab.OLLAMA
		assertFalse(ollama.configuration(settings).showsFieldErrors(ollama.configurationMode()))
		assertTrue(ollama.configuration(settings).copy(baseUrl = "").showsFieldErrors(ollama.configurationMode()))
	}
}
