import com.vanniktech.maven.publish.AndroidSingleVariantLibrary

plugins {
    id("com.android.library")
    id("org.jetbrains.kotlin.android")
    id("com.vanniktech.maven.publish")
    signing
}

group = "global.mixa"
version = "1.0.0-beta.2"

android {
    namespace = "global.mixa.sdk"
    compileSdk = 36

    defaultConfig {
        minSdk = 23
        // Without "-beta.2", so that the server sees the same number from both platforms.
        buildConfigField("String", "SDK_VERSION", "\"${version.toString().substringBefore('-')}\"")
    }

    buildFeatures {
        buildConfig = true
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }
}

kotlin {
    explicitApi()
    // Lets apps that still use Kotlin 1.8 or 1.9 build with the SDK.
    coreLibrariesVersion = "1.9.0"
    compilerOptions {
        languageVersion.set(org.jetbrains.kotlin.gradle.dsl.KotlinVersion.KOTLIN_1_9)
        apiVersion.set(org.jetbrains.kotlin.gradle.dsl.KotlinVersion.KOTLIN_1_9)
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11)
    }
}

dependencies {
    testImplementation("junit:junit:4.13.2")
    // android.jar only has stubs of org.json; unit tests need the real classes.
    testImplementation("org.json:json:20240303")
}

mavenPublishing {
    publishToMavenCentral() // Uploads only. Publish it by hand on central.sonatype.com.
    signAllPublications()
    coordinates("global.mixa", "mixa-android", version.toString())
    configure(AndroidSingleVariantLibrary("release", sourcesJar = true, publishJavadocJar = true))
    pom {
        name.set("Mixa SDK for Android")
        description.set("Creator attribution and commerce events for Android shopping apps.")
        url.set("https://github.com/mixa-global/mixa-sdk")
        inceptionYear.set("2026")
        licenses {
            license {
                name.set("The Apache License, Version 2.0")
                url.set("https://www.apache.org/licenses/LICENSE-2.0.txt")
            }
        }
        developers {
            developer {
                id.set("mixa-global")
                name.set("Mixa")
                url.set("https://github.com/mixa-global")
            }
        }
        scm {
            url.set("https://github.com/mixa-global/mixa-sdk")
            connection.set("scm:git:https://github.com/mixa-global/mixa-sdk.git")
            developerConnection.set("scm:git:ssh://git@github.com/mixa-global/mixa-sdk.git")
        }
    }
}

// Signs with the gpg program and the signing.gnupg.* values in ~/.gradle/gradle.properties.
signing {
    useGpgCmd()
}
