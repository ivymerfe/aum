@MainActor final class Config: ConfigCore {
    @UserDefault var altKeys = true
    @UserDefault var swapOptionCommand = true
    @UserDefault var layoutSwitcher = true
    @UserDefault var windowControls = true
    @UserDefault var sideButtonNavigation = true

    @UserDefault var betterDisplayRotation = true
    @UserDefault var mouseScrolling = false

    @UserDefault var cmdTabSwitcher = true
    @UserDefault var altTapSwitcher = true
    @UserDefault var groupSwitcher = true
    @UserDefault var gestureSwitcher = true

    @UserDefault var touchMiddleClick = true
    @UserDefault var tapToClick = SystemPermissions.getIsSystemTapToClickEnabled
    @UserDefault var touchNavigation = true
    @UserDefault var touchRightClick = true
}
