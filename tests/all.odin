// Keep tests in the packages they exercise. The aggregate runner uses -all-packages.
package suite

@(require) import "../layout"
@(require) import "../input"
@(require) import "../edit"
@(require) import "../text"
@(require) import "../scene"
@(require) import "../host"
@(require) import "../gpu"
@(require) import "../present"
@(require) import "../present/wsi"
@(require) import "../integration"
@(require) import "../dxvk"
@(require) import "../desktop"
@(require) import host_glfw "../host/glfw"
@(require) import desktop_glfw "../desktop/glfw"
