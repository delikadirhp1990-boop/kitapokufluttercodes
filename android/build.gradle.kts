// Android Gradle Plugin 9.0+ ve Flutter 3.44 ile uyumlu
allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

// Derleme çıktılarını ana proje kökündeki "build" klasörüne yönlendirir
val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

// Her alt modülün build dizinini, ana build klasörü altında kendi adıyla oluşturur
subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}

// App modülünün değerlendirilmesini diğer modüllere bağımlı kılar
subprojects {
    project.evaluationDependsOn(":app")
}

// Temizleme görevi: tüm build çıktılarını siler
tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}