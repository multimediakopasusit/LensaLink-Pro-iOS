#import <Foundation/Foundation.h>
#import <Capacitor/Capacitor.h>

CAP_PLUGIN(UsbPtpCameraPlugin, "UsbPtpCamera",
    CAP_PLUGIN_METHOD(connectCamera, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(getConnectionStatus, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(disconnectCamera, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(saveImageToGallery, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(ackPhoto, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(flushPendingPhotos, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(capturePhoto, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(getLocalIp, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(startTvServer, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(stopTvServer, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(updateTvState, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(startFtpServer, CAPPluginReturnPromise);
    CAP_PLUGIN_METHOD(stopFtpServer, CAPPluginReturnPromise);
)
