package com.moqserver.studio

import com.moqserver.studio.data.AISettings
import io.github.maniramezan.kmpcomponents.ApiKeyRequirement
import io.github.maniramezan.kmpcomponents.ProviderConfigurationField
import io.github.maniramezan.kmpcomponents.ProviderConfigurationMode
import io.github.maniramezan.kmpcomponents.ProviderConfigurationState
import io.github.maniramezan.kmpcomponents.ProviderIdentitySource
import io.github.maniramezan.kmpcomponents.validate

/**
 * The fields the provider form shows and validation checks. The provider is picked outside the form, and the
 * local provider has no key, so its key is hidden and never validated or cleared.
 */
internal fun AIProviderTab.configurationMode(): ProviderConfigurationMode = ProviderConfigurationMode(
	identity = ProviderIdentitySource.EXTERNAL,
	apiKey = if (this == AIProviderTab.OLLAMA) ApiKeyRequirement.HIDDEN else ApiKeyRequirement.REQUIRED,
)

/**
 * Whether the provider form shows its field errors. A blank key alone never turns them on, so an untouched hosted
 * provider shows no error; the Test Connection hint covers it. The form shows all errors or none, so once the base
 * URL or model is invalid a blank key is flagged too.
 */
internal fun ProviderConfigurationState.showsFieldErrors(mode: ProviderConfigurationMode): Boolean =
	validate(mode).keys.any { it != ProviderConfigurationField.API_KEY }

internal fun AIProviderTab.configuration(settings: AISettings): ProviderConfigurationState = when (this) {
	AIProviderTab.OLLAMA -> ProviderConfigurationState(label, settings.ollama.baseUrl, settings.ollama.defaultModel)
	AIProviderTab.OPENAI -> ProviderConfigurationState(
		label,
		settings.openai.baseUrl,
		settings.openai.defaultModel,
		settings.openai.apiKey,
	)
	AIProviderTab.ANTHROPIC -> ProviderConfigurationState(
		label,
		settings.anthropic.baseUrl,
		settings.anthropic.defaultModel,
		settings.anthropic.apiKey,
	)
	AIProviderTab.GEMINI -> ProviderConfigurationState(
		label,
		settings.gemini.baseUrl,
		settings.gemini.defaultModel,
		settings.gemini.apiKey,
	)
}

internal fun AISettings.withProviderConfiguration(provider: AIProviderTab, configuration: ProviderConfigurationState): AISettings =
	when (provider) {
		AIProviderTab.OLLAMA -> copy(
			ollama = ollama.copy(baseUrl = configuration.baseUrl, defaultModel = configuration.model),
		)
		AIProviderTab.OPENAI -> copy(
			openai = openai.copy(
				baseUrl = configuration.baseUrl,
				defaultModel = configuration.model,
				apiKey = configuration.apiKey,
			),
		)
		AIProviderTab.ANTHROPIC -> copy(
			anthropic = anthropic.copy(
				baseUrl = configuration.baseUrl,
				defaultModel = configuration.model,
				apiKey = configuration.apiKey,
			),
		)
		AIProviderTab.GEMINI -> copy(
			gemini = gemini.copy(
				baseUrl = configuration.baseUrl,
				defaultModel = configuration.model,
				apiKey = configuration.apiKey,
			),
		)
	}
