plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.serialization)
}

dependencies {
    implementation(projects.studioDomain)
    implementation(projects.studioLogging)
    implementation(libs.coroutines.core)
    implementation(libs.kotlinx.serialization.json)
    // The providers take an HttpClient in their public constructors, so callers compile against it.
    api(libs.ktor.client.core)
    implementation(libs.ktor.client.cio)
    implementation(libs.ktor.client.content.negotiation)
    implementation(libs.ktor.serialization.kotlinx.json)
	implementation(libs.slf4j.api)
	implementation(libs.kenwork.network.core)

    testImplementation(kotlin("test"))
    testImplementation(libs.coroutines.test)
    testImplementation(libs.ktor.client.mock)
    testImplementation(libs.ktor.client.content.negotiation)
    testImplementation(libs.ktor.serialization.kotlinx.json)
}

kotlin {

}
