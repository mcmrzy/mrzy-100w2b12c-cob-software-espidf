allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
// flutter_blue_plus 1.35.5 的 Android 模块把 compileSdk 钉在 33，
// 其传递依赖（androidx.fragment 1.7.1 等）要求 compileSdk ≥ 34，这里统一抬到 36。
// 必须在 evaluationDependsOn 触发子项目评估之前注册。
subprojects {
    afterEvaluate {
        val androidExtension = extensions.findByName("android")
        if (androidExtension is com.android.build.gradle.LibraryExtension) {
            if (androidExtension.compileSdk != null && androidExtension.compileSdk!! < 36) {
                androidExtension.compileSdk = 36
            }
        }
    }
}

subprojects {
    project.evaluationDependsOn(":app")
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
