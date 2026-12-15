#import <Foundation/Foundation.h>
#import <CoreBluetooth/CoreBluetooth.h>
#import <IOBluetooth/IOBluetooth.h>
#include <stdint.h>
#include <stddef.h>
#include <string.h>

typedef void (*ms_ble_cb_t)(uint16_t uuid16, const uint8_t *data, size_t len, int16_t rssi, void *ctx);
typedef void (*ms_rfcomm_data_cb_t)(const uint8_t *data, size_t len, void *ctx);
typedef void (*ms_rfcomm_closed_cb_t)(void *ctx);

@interface MSBleScanner : NSObject <CBCentralManagerDelegate>
@property (nonatomic, strong) CBCentralManager *central;
@property (nonatomic, strong) CBUUID *targetUuid;
@property (nonatomic, assign) uint16_t uuid16;
@property (nonatomic, assign) ms_ble_cb_t callback;
@property (nonatomic, assign) void *ctx;
@property (nonatomic, assign) BOOL stopped;
@end

@implementation MSBleScanner
- (instancetype)initWithUuid16:(uint16_t)uuid16 cb:(ms_ble_cb_t)cb ctx:(void *)ctx {
    self = [super init];
    if (self) {
        _uuid16 = uuid16;
        _callback = cb;
        _ctx = ctx;
        _stopped = NO;
        NSString *uuidStr = [NSString stringWithFormat:@"%04X", uuid16];
        _targetUuid = [CBUUID UUIDWithString:uuidStr];
        dispatch_queue_t q = dispatch_queue_create("dev.materialshare.ble.scan", DISPATCH_QUEUE_SERIAL);
        _central = [[CBCentralManager alloc] initWithDelegate:self queue:q options:@{CBCentralManagerOptionShowPowerAlertKey: @NO}];
    }
    return self;
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (self.stopped) return;
    if (central.state == CBManagerStatePoweredOn) {
        [central scanForPeripheralsWithServices:@[self.targetUuid]
                                        options:@{CBCentralManagerScanOptionAllowDuplicatesKey: @YES}];
    }
}

- (void)centralManager:(CBCentralManager *)central
 didDiscoverPeripheral:(CBPeripheral *)peripheral
     advertisementData:(NSDictionary<NSString *, id> *)advertisementData
                  RSSI:(NSNumber *)RSSI {
    if (self.stopped || !self.callback) return;
    NSDictionary *svcData = advertisementData[CBAdvertisementDataServiceDataKey];
    if (![svcData isKindOfClass:[NSDictionary class]]) return;
    NSData *payload = svcData[self.targetUuid];
    if (![payload isKindOfClass:[NSData class]] || payload.length == 0) return;
    int16_t rssiVal = (int16_t)[RSSI shortValue];
    self.callback(self.uuid16, (const uint8_t *)payload.bytes, (size_t)payload.length, rssiVal, self.ctx);
}

- (void)stop {
    self.stopped = YES;
    self.callback = NULL;
    if (self.central.state == CBManagerStatePoweredOn) {
        [self.central stopScan];
    }
    self.central.delegate = nil;
}
@end

@interface MSBleAdvertiser : NSObject <CBPeripheralManagerDelegate>
@property (nonatomic, strong) CBPeripheralManager *peripheral;
@property (nonatomic, strong) CBUUID *targetUuid;
@property (nonatomic, assign) BOOL stopped;
@end

@implementation MSBleAdvertiser
- (instancetype)initWithUuid16:(uint16_t)uuid16 {
    self = [super init];
    if (self) {
        _stopped = NO;
        NSString *uuidStr = [NSString stringWithFormat:@"%04X", uuid16];
        _targetUuid = [CBUUID UUIDWithString:uuidStr];
        dispatch_queue_t q = dispatch_queue_create("dev.materialshare.ble.adv", DISPATCH_QUEUE_SERIAL);
        _peripheral = [[CBPeripheralManager alloc] initWithDelegate:self queue:q options:@{CBPeripheralManagerOptionShowPowerAlertKey: @NO}];
    }
    return self;
}

- (void)peripheralManagerDidUpdateState:(CBPeripheralManager *)peripheral {
    if (self.stopped) return;
    if (peripheral.state == CBManagerStatePoweredOn) {
        [peripheral startAdvertising:@{CBAdvertisementDataServiceUUIDsKey: @[self.targetUuid]}];
    }
}

- (void)stop {
    self.stopped = YES;
    if (self.peripheral.state == CBManagerStatePoweredOn) {
        [self.peripheral stopAdvertising];
    }
    self.peripheral.delegate = nil;
}
@end

@interface MSRfcommClient : NSObject <IOBluetoothRFCOMMChannelDelegate>
@property (nonatomic, strong) IOBluetoothRFCOMMChannel *channel;
@property (nonatomic, assign) ms_rfcomm_data_cb_t onData;
@property (nonatomic, assign) ms_rfcomm_closed_cb_t onClosed;
@property (nonatomic, assign) void *ctx;
@property (nonatomic, assign) BOOL closed;
@end

@implementation MSRfcommClient
- (void)rfcommChannelData:(IOBluetoothRFCOMMChannel *)rfcommChannel
                     data:(void *)dataPointer
                   length:(size_t)dataLength {
    if (self.closed || !self.onData || !dataPointer || dataLength == 0) return;
    self.onData((const uint8_t *)dataPointer, dataLength, self.ctx);
}

- (void)rfcommChannelClosed:(IOBluetoothRFCOMMChannel *)rfcommChannel {
    if (!self.closed) {
        self.closed = YES;
        if (self.onClosed) {
            self.onClosed(self.ctx);
        }
    }
}
@end

void *ms_macos_ble_start_scan(uint16_t uuid16, ms_ble_cb_t cb, void *ctx) {
    @autoreleasepool {
        MSBleScanner *scanner = [[MSBleScanner alloc] initWithUuid16:uuid16 cb:cb ctx:ctx];
        return (void *)CFBridgingRetain(scanner);
    }
}

void ms_macos_ble_stop_scan(void *handle) {
    if (!handle) return;
    @autoreleasepool {
        MSBleScanner *scanner = (MSBleScanner *)CFBridgingRelease(handle);
        [scanner stop];
    }
}

void *ms_macos_ble_start_adv(uint16_t uuid16) {
    @autoreleasepool {
        MSBleAdvertiser *adv = [[MSBleAdvertiser alloc] initWithUuid16:uuid16];
        return (void *)CFBridgingRetain(adv);
    }
}

void ms_macos_ble_stop_adv(void *handle) {
    if (!handle) return;
    @autoreleasepool {
        MSBleAdvertiser *adv = (MSBleAdvertiser *)CFBridgingRelease(handle);
        [adv stop];
    }
}

void *ms_macos_rfcomm_connect(const uint8_t mac[6],
                              ms_rfcomm_data_cb_t on_data,
                              ms_rfcomm_closed_cb_t on_closed,
                              void *ctx) {
    if (!mac) return NULL;
    @autoreleasepool {
        BluetoothDeviceAddress addr;
        memcpy(addr.data, mac, 6);
        IOBluetoothDevice *device = [IOBluetoothDevice deviceWithAddress:&addr];
        if (!device) return NULL;

        static const uint8_t kNearbyUuidBytes[16] = {
            0xce, 0xc6, 0x15, 0x66, 0xdc, 0x19, 0x30, 0xa3,
            0xb6, 0x6c, 0x1d, 0xe5, 0xcd, 0xc9, 0xa3, 0x23
        };
        IOBluetoothSDPUUID *svcUuid = [IOBluetoothSDPUUID uuidWithBytes:kNearbyUuidBytes length:16];
        [device performSDPQuery:nil uuids:@[svcUuid]];
        IOBluetoothSDPServiceRecord *record = [device getServiceRecordForUUID:svcUuid];
        if (!record) return NULL;

        BluetoothRFCOMMChannelID channelID = 0;
        if ([record getRFCOMMChannelID:&channelID] != kIOReturnSuccess || channelID == 0) {
            return NULL;
        }

        MSRfcommClient *client = [[MSRfcommClient alloc] init];
        client.onData = on_data;
        client.onClosed = on_closed;
        client.ctx = ctx;
        client.closed = NO;

        IOBluetoothRFCOMMChannel *channel = nil;
        IOReturn status = [device openRFCOMMChannelSync:&channel withChannelID:channelID delegate:client];
        if (status != kIOReturnSuccess || !channel) {
            return NULL;
        }
        client.channel = channel;
        return (void *)CFBridgingRetain(client);
    }
}

int ms_macos_rfcomm_write(void *handle, const uint8_t *data, size_t len) {
    if (!handle || !data || len == 0) return -1;
    @autoreleasepool {
        MSRfcommClient *client = (__bridge MSRfcommClient *)handle;
        if (client.closed || !client.channel) return -1;
        BluetoothRFCOMMMTU mtu = [client.channel getMTU];
        if (mtu == 0) mtu = 512;
        size_t offset = 0;
        while (offset < len) {
            size_t chunk = len - offset;
            if (chunk > mtu) chunk = mtu;
            IOReturn r = [client.channel writeSync:(void *)(data + offset) length:(UInt16)chunk];
            if (r != kIOReturnSuccess) return -1;
            offset += chunk;
        }
        return 0;
    }
}

void ms_macos_rfcomm_close(void *handle) {
    if (!handle) return;
    @autoreleasepool {
        MSRfcommClient *client = (MSRfcommClient *)CFBridgingRelease(handle);
        client.closed = YES;
        client.onData = NULL;
        client.onClosed = NULL;
        if (client.channel) {
            [client.channel setDelegate:nil];
            [client.channel closeChannel];
            client.channel = nil;
        }
    }
}
