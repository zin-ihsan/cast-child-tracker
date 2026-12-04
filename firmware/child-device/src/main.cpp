    #include <Arduino.h>
    #include <Wire.h>
    #include <Adafruit_GFX.h>
    #include <Adafruit_SH110X.h>
    #include <TinyGPS++.h>
    #include <math.h>
    #include <BLEDevice.h>
    #include <BLEServer.h>
    #include <BLEUtils.h>
    #include <BLE2902.h>
    #include "esp_task_wdt.h"

    #define WDT_TIMEOUT 60
    #define GPS_RX 44
    #define GPS_TX 43
    #define GSM_RX D8
    #define GSM_TX D9
    #define BTN_SOS D1

    #define SCREEN_WIDTH  128
    #define SCREEN_HEIGHT 64
    #define OLED_RESET    -1
    #define I2C_ADDRESS   0x3C

    String firebaseURL =
      "https://cast-firebase-d5c59-default-rtdb.firebaseio.com/"
      "t2Wl2STMAdyo606nFFIOGLhbBn2ibbjJDhbdy1At.json";

    #define SERVICE_UUID  "80081f56-4cd9-4ddf-b6a7-9e6a4c390d09"
    #define CHAR_TX_UUID  "0bf25e6c-e637-4525-bfb8-1e90b6319e5b"
    #define CHAR_RX_UUID  "bde7e756-dafc-4f89-9142-9c3fc2035031"

    enum DeviceMode  { MODE_BLE_WAIT, MODE_BLE_CONNECTED, MODE_GPS };
    enum ZoneStatus  { ZONE_SAFE, ZONE_DANGER, ZONE_SEARCHING, ZONE_RECONNECT };
    enum GsmStatus   { GSM_IDLE, GSM_CONNECTING, GSM_SENDING, GSM_SUCCESS, GSM_ERROR };

    volatile DeviceMode currentMode = MODE_BLE_WAIT;
    volatile ZoneStatus zoneStatus  = ZONE_RECONNECT;
    volatile GsmStatus  gsmStatus   = GSM_IDLE;

    portMUX_TYPE coordMux = portMUX_INITIALIZER_UNLOCKED;
    double dangerLat = 0.0;
    double dangerLng = 0.0;

    volatile bool sosActive     = false;
    volatile bool sosLastState  = false;
    volatile bool sosSendFlag   = false;

    HardwareSerial gsm(1);
    HardwareSerial gpsSerial(2);
    TinyGPSPlus gps;

    Adafruit_SH1106G display(SCREEN_WIDTH, SCREEN_HEIGHT, &Wire, OLED_RESET);

    BLEServer*         pServer  = nullptr;
    BLECharacteristic* pTxChar  = nullptr;
    volatile bool deviceConnected     = false;
    SemaphoreHandle_t bleDisconnectSem = nullptr;
    SemaphoreHandle_t sosSem           = nullptr;
    unsigned long lastSendTime        = 0;
    const unsigned long SEND_INTERVAL = 5000;

    void sendCommand(String cmd, int waitTime = 3000) {
      Serial.println("\nSEND : " + cmd);
      gsm.println(cmd);
      long start = millis();
      while (millis() - start < waitTime) {
        esp_task_wdt_reset();
        while (gsm.available()) Serial.write(gsm.read());
      }
    }

    class MyServerCallbacks : public BLEServerCallbacks {
      void onConnect(BLEServer* pServer) override {
        deviceConnected = true;
        currentMode     = MODE_BLE_CONNECTED;
        zoneStatus      = ZONE_SAFE;
        Serial.println("BLE TERHUBUNG");
      }
      void onDisconnect(BLEServer* pServer) override {
        deviceConnected = false;
        Serial.println("BLE TERPUTUS");
        currentMode = MODE_GPS;
        if (gps.location.isValid()) {
          portENTER_CRITICAL(&coordMux);
          dangerLat = gps.location.lat();
          dangerLng = gps.location.lng();
          portEXIT_CRITICAL(&coordMux);
          zoneStatus = ZONE_DANGER;
        } else {
          zoneStatus = ZONE_SEARCHING;
        }
        xSemaphoreGiveFromISR(bleDisconnectSem, NULL);
        delay(200);
        BLEDevice::startAdvertising();
        Serial.println("BLE ADVERTISING ULANG");
      }
    };

    void drawGsmSendingAnim(int tick) {
      int cx = 20, cy = 40;
      int phase = (tick / 4) % 4;
      for (int w = 0; w < 3; w++) {
        int r = 6 + w * 5;
        if (w < phase) display.drawCircle(cx, cy, r, SH110X_WHITE);
      }
      display.fillCircle(cx, cy, 3, SH110X_WHITE);
      int arrowStep = (tick / 6) % 5;
      for (int i = 0; i < 3; i++) {
        int ax = 26 + 14 + i * 7 + arrowStep * 2;
        if (ax < 40) {
          display.drawPixel(ax,     cy,   SH110X_WHITE);
          display.drawPixel(ax - 1, cy - 1, SH110X_WHITE);
          display.drawPixel(ax - 1, cy + 1, SH110X_WHITE);
        }
      }
      display.drawFastVLine(42, 15, 49, SH110X_WHITE);
      display.setTextSize(1);
      display.setCursor(48, 20);
      display.print("Mengirim...");
      int dotCount = (tick / 8) % 4;
      for (int i = 0; i < dotCount; i++)
        display.fillCircle(48 + i * 8, 34, 2, SH110X_WHITE);
      display.setCursor(48, 44);
      display.print("ke Firebase");
    }

    void drawGsmSuccessAnim(int tick) {
      int cx = 20, cy = 40;
      display.drawCircle(cx, cy, 12, SH110X_WHITE);
      display.drawLine(cx - 5, cy,     cx - 1, cy + 5, SH110X_WHITE);
      display.drawLine(cx - 1, cy + 5, cx + 6, cy - 4, SH110X_WHITE);
      if ((tick / 10) % 2 == 0) display.drawCircle(cx, cy, 14, SH110X_WHITE);
      display.drawFastVLine(42, 15, 49, SH110X_WHITE);
      display.setTextSize(1);
      display.setCursor(48, 20);
      display.print("Terkirim!");
      display.setCursor(48, 34);
      display.print("Firebase OK");
    }

    void drawGsmErrorAnim(int tick) {
      int cx = 20, cy = 40;
      if ((tick / 12) % 2 == 0) {
        display.drawCircle(cx, cy, 12, SH110X_WHITE);
        display.drawLine(cx - 5, cy - 5, cx + 5, cy + 5, SH110X_WHITE);
        display.drawLine(cx + 5, cy - 5, cx - 5, cy + 5, SH110X_WHITE);
      }
      display.drawFastVLine(42, 15, 49, SH110X_WHITE);
      display.setTextSize(1);
      display.setCursor(48, 20);
      display.print("GSM ERROR!");
      display.setCursor(48, 34);
      display.print("Coba ulang..");
    }

    void drawGsmConnectingAnim(int tick) {
      int cx = 20, cy = 40;
      float angle = tick * 0.15f;
      int r = 11;
      int bx = cx + (int)(r * cos(angle));
      int by = cy + (int)(r * sin(angle));
      display.drawCircle(cx, cy, r,     SH110X_WHITE);
      display.drawCircle(cx, cy, r - 4, SH110X_WHITE);
      display.fillCircle(bx, by, 2, SH110X_WHITE);
      display.drawFastVLine(42, 15, 49, SH110X_WHITE);
      display.setTextSize(1);
      display.setCursor(48, 20);
      display.print("Konek GPRS");
      int dotCount = (tick / 10) % 4;
      for (int i = 0; i < dotCount; i++)
        display.fillCircle(48 + i * 8, 34, 2, SH110X_WHITE);
    }

    void oledTask(void *pvParameters) {
      int tick = 0;
      int dangerDisplayTick = 0;
      bool showLatLng = true;

      while (1) {
        tick++;
        dangerDisplayTick++;
        if (dangerDisplayTick >= 75) {
          dangerDisplayTick = 0;
          showLatLng = !showLatLng;
        }

        display.clearDisplay();
        display.setTextColor(SH110X_WHITE);
        display.setTextSize(1);
        display.setCursor(2, 2);
        display.print("ChildTracker");
        display.drawFastHLine(0, 14, 128, SH110X_WHITE);

        if (sosActive) {
          portENTER_CRITICAL(&coordMux);
          double sosLat = dangerLat;
          double sosLng = dangerLng;
          portEXIT_CRITICAL(&coordMux);

          display.fillRect(0, 15, 128, 10, SH110X_WHITE);
          display.setTextColor(SH110X_BLACK);
          display.setTextSize(1);
          display.setCursor(30, 17);
          display.print("!! SOS AKTIF !!");
          display.setTextColor(SH110X_WHITE);

          display.setTextSize(1);
          display.setCursor(0, 28);
          display.print("Minta Bantuan!");

          char latStr[22], lngStr[22];
          snprintf(latStr, sizeof(latStr), "%.6f", sosLat);
          snprintf(lngStr, sizeof(lngStr), "%.6f", sosLng);

          display.setCursor(0, 38);
          display.print("Lat:");
          display.setCursor(0, 46);
          display.print(latStr);
          display.setCursor(0, 55);
          display.print(lngStr);

        } else if (currentMode == MODE_BLE_WAIT || zoneStatus == ZONE_RECONNECT) {
          int cx = 22, cy = 40;
          int lensR = 13;
          display.drawCircle(cx, cy, lensR,     SH110X_WHITE);
          display.drawCircle(cx, cy, lensR - 1, SH110X_WHITE);
          float orbitAngle = tick * 0.18f;
          int orbitR = lensR - 4;
          int bx = cx + (int)(orbitR * cos(orbitAngle));
          int by = cy + (int)(orbitR * sin(orbitAngle));
          display.fillCircle(bx, by, 2, SH110X_WHITE);
          for (int t = 1; t <= 3; t++) {
            float ta = orbitAngle - t * 0.25f;
            int tx = cx + (int)(orbitR * cos(ta));
            int ty = cy + (int)(orbitR * sin(ta));
            display.drawPixel(tx, ty, SH110X_WHITE);
          }
          float handleAngle = orbitAngle + M_PI * 0.75f;
          int hx1 = cx + (int)(lensR * cos(handleAngle));
          int hy1 = cy + (int)(lensR * sin(handleAngle));
          int hx2 = cx + (int)((lensR + 8) * cos(handleAngle));
          int hy2 = cy + (int)((lensR + 8) * sin(handleAngle));
          display.drawLine(hx1,   hy1, hx2,   hy2, SH110X_WHITE);
          display.drawLine(hx1+1, hy1, hx2+1, hy2, SH110X_WHITE);
          display.drawFastVLine(42, 15, 49, SH110X_WHITE);
          display.setTextSize(1);
          display.setCursor(48, 24);
          display.print("Connect");
          int dotCount = (tick / 10) % 4;
          for (int i = 0; i < dotCount; i++)
            display.fillCircle(48 + i*8, 36, 2, SH110X_WHITE);

        } else if (zoneStatus == ZONE_SAFE) {
          int cx = 20, cy = 40;
          display.drawLine(cx,    cy-12, cx+10, cy-6,  SH110X_WHITE);
          display.drawLine(cx+10, cy-6,  cx+10, cy+4,  SH110X_WHITE);
          display.drawLine(cx+10, cy+4,  cx,    cy+13, SH110X_WHITE);
          display.drawLine(cx,    cy+13, cx-10, cy+4,  SH110X_WHITE);
          display.drawLine(cx-10, cy+4,  cx-10, cy-6,  SH110X_WHITE);
          display.drawLine(cx-10, cy-6,  cx,    cy-12, SH110X_WHITE);
          display.drawLine(cx-4,  cy+1,  cx,    cy+5,  SH110X_WHITE);
          display.drawLine(cx,    cy+5,  cx+5,  cy-2,  SH110X_WHITE);
          int pulseR = 14 + ((tick / 10) % 5);
          display.drawCircle(cx, cy, pulseR, SH110X_WHITE);
          display.drawFastVLine(42, 15, 49, SH110X_WHITE);
          display.setTextSize(1);
          display.setCursor(48, 24);
          display.print("Zona Aman");
          int dotCount = (tick / 10) % 4;
          for (int i = 0; i < dotCount; i++)
            display.fillCircle(48 + i*8, 36, 2, SH110X_WHITE);

        } else if (zoneStatus == ZONE_SEARCHING) {
          int cx = 20, cy = 40, maxR = 16;
          display.drawCircle(cx, cy, maxR,      SH110X_WHITE);
          display.drawCircle(cx, cy, maxR - 5,  SH110X_WHITE);
          display.drawCircle(cx, cy, maxR - 10, SH110X_WHITE);
          float angle = tick * 0.12f;
          display.drawLine(cx, cy,
            cx + (int)(maxR * cos(angle)),
            cy + (int)(maxR * sin(angle)), SH110X_WHITE);
          display.drawLine(cx, cy,
            cx + (int)((maxR-5) * cos(angle + 2.2f)),
            cy + (int)((maxR-5) * sin(angle + 2.2f)), SH110X_WHITE);
          display.drawFastVLine(42, 15, 49, SH110X_WHITE);
          display.setTextSize(1);
          display.setCursor(48, 24);
          display.print("Cari Satelit");
          int dotCount = (tick / 10) % 4;
          for (int i = 0; i < dotCount; i++)
            display.fillCircle(48 + i*8, 36, 2, SH110X_WHITE);

        } else if (zoneStatus == ZONE_DANGER) {
          if (showLatLng) {
            if ((tick / 15) % 2 == 0) {
              display.fillRect(0, 15, 128, 49, SH110X_WHITE);
              display.setTextColor(SH110X_BLACK);
            } else {
              display.setTextColor(SH110X_WHITE);
            }
            display.setTextSize(1);
            display.setCursor(22, 18);
            display.print("!! BAHAYA !!");
            display.setTextColor(SH110X_WHITE);
            display.drawFastHLine(0, 28, 128, SH110X_WHITE);
            portENTER_CRITICAL(&coordMux);
            double dispLat = dangerLat;
            double dispLng = dangerLng;
            portEXIT_CRITICAL(&coordMux);
            char latStr[22], lngStr[22];
            snprintf(latStr, sizeof(latStr), "%.6f", dispLat);
            snprintf(lngStr, sizeof(lngStr), "%.6f", dispLng);
            display.setCursor(0, 32);
            display.print("Lat:");
            display.setCursor(0, 42);
            display.print(latStr);
            display.setCursor(0, 54);
            display.print(lngStr);
          } else {
            if (gsmStatus == GSM_SENDING) {
              drawGsmSendingAnim(tick);
            } else if (gsmStatus == GSM_SUCCESS) {
              drawGsmSuccessAnim(tick);
            } else if (gsmStatus == GSM_ERROR) {
              drawGsmErrorAnim(tick);
            } else {
              drawGsmConnectingAnim(tick);
            }
          }
        }

        display.display();
        vTaskDelay(40 / portTICK_PERIOD_MS);
      }
    }

    void gpsTask(void *pvParameters) {
      bool sudahPrintBelumFix = false;
      while (1) {
        while (gpsSerial.available()) gps.encode(gpsSerial.read());
        if (currentMode == MODE_GPS) {
          if (deviceConnected) {
            currentMode        = MODE_BLE_CONNECTED;
            zoneStatus         = ZONE_SAFE;
            sudahPrintBelumFix = false;
          }
          if (gps.location.isValid()) {
            sudahPrintBelumFix = false;
            if (zoneStatus == ZONE_SEARCHING) {
              portENTER_CRITICAL(&coordMux);
              dangerLat = gps.location.lat();
              dangerLng = gps.location.lng();
              portEXIT_CRITICAL(&coordMux);
              zoneStatus = ZONE_DANGER;
            }
            if (zoneStatus == ZONE_DANGER) {
              portENTER_CRITICAL(&coordMux);
              dangerLat = gps.location.lat();
              dangerLng = gps.location.lng();
              portEXIT_CRITICAL(&coordMux);
            }
            Serial.printf("GPS: %.6f, %.6f | SAT: %d\n",
              gps.location.lat(), gps.location.lng(), gps.satellites.value());
          } else {
            if (!sudahPrintBelumFix) {
              Serial.println("GPS BELUM FIX, menunggu satelit...");
              sudahPrintBelumFix = true;
            }
            if (!deviceConnected) zoneStatus = ZONE_SEARCHING;
          }
        }
        vTaskDelay(1000 / portTICK_PERIOD_MS);
      }
    }

    void initGPRS() {
      sendCommand("AT+SAPBR=3,1,\"CONTYPE\",\"GPRS\"");
      sendCommand("AT+SAPBR=3,1,\"APN\",\"indosatgprs\"");
      sendCommand("AT+SAPBR=1,1", 10000);
      sendCommand("AT+SAPBR=2,1");
      Serial.println("GPRS READY");
    }

    void ensureGPRS() {
      gsm.println("AT+SAPBR=2,1");
      esp_task_wdt_reset();
      delay(2000);
      esp_task_wdt_reset();
      String resp = "";
      while (gsm.available()) resp += (char)gsm.read();
      Serial.println("SAPBR STATUS: " + resp);
      if (resp.indexOf("+SAPBR: 1,1") == -1) {
        Serial.println("GPRS TERPUTUS, RECONNECT...");
        sendCommand("AT+SAPBR=0,1", 3000);
        esp_task_wdt_reset();
        delay(1000);
        esp_task_wdt_reset();
        sendCommand("AT+SAPBR=1,1", 10000);
      } else {
        Serial.println("GPRS MASIH AKTIF");
      }
    }

    void PostToFirebase(double lat, double lng, bool gpsFixed, bool sos) {
      gsmStatus = GSM_SENDING;

      sendCommand("AT+HTTPTERM", 2000);
      esp_task_wdt_reset();
      delay(500);
      esp_task_wdt_reset();
      sendCommand("AT+HTTPINIT");
      sendCommand("AT+HTTPSSL=1");
      sendCommand("AT+HTTPPARA=\"CID\",1");
      sendCommand("AT+HTTPPARA=\"URL\",\"" + firebaseURL + "\"");
      sendCommand("AT+HTTPPARA=\"CONTENT\",\"application/json\"");

      String json = "{";
      json += "\"sos\":"     + String(sos ? "true" : "false") + ",";
      json += "\"gpsFixed\":" + String(gpsFixed ? "true" : "false") + ",";
      json += "\"lat\":"      + String(lat, 6) + ",";
      json += "\"lng\":"      + String(lng, 6);
      json += "}";

      gsm.print("AT+HTTPDATA=");
      gsm.print(json.length());
      gsm.println(",10000");
      esp_task_wdt_reset();
      delay(1000);
      while (gsm.available()) Serial.write(gsm.read());

      Serial.println("\nSEND JSON:"); Serial.println(json);
      gsm.print(json);
      esp_task_wdt_reset();
      delay(2000);
      esp_task_wdt_reset();
      delay(2000);
      esp_task_wdt_reset();
      delay(1000);
      while (gsm.available()) Serial.write(gsm.read());

      sendCommand("AT+HTTPACTION=1", 20000);

      String httpResp = "";
      gsm.println("AT+HTTPREAD");
      long start = millis();
      while (millis() - start < 10000) {
        esp_task_wdt_reset();
        while (gsm.available()) {
          char c = gsm.read();
          Serial.write(c);
          httpResp += c;
        }
      }

      if (httpResp.indexOf("200") >= 0 || httpResp.indexOf("lat") >= 0) {
        gsmStatus = GSM_SUCCESS;
        Serial.println("\nFIREBASE SUKSES!");
      } else {
        gsmStatus = GSM_ERROR;
        Serial.println("\nFIREBASE GAGAL!");
      }
    }

    void sosTask(void *pvParameters) {
      while (1) {
        bool btnState = (digitalRead(BTN_SOS) == LOW);

        if (btnState && !sosLastState) {
          sosActive    = true;
          sosLastState = true;

          portENTER_CRITICAL(&coordMux);
          double lat = dangerLat;
          double lng = dangerLng;
          portEXIT_CRITICAL(&coordMux);

          Serial.println("=== SOS AKTIF ===");
          Serial.printf("Lat: %.6f\n", lat);
          Serial.printf("Lng: %.6f\n", lng);
          Serial.printf("GPS Fix: %s\n", gps.location.isValid() ? "YA" : "BELUM");
          Serial.println("=================");

          if (deviceConnected && pTxChar != nullptr) {
            String bleMsg = "SOS:" + String(lat, 6) + "," + String(lng, 6);
            pTxChar->setValue(bleMsg.c_str());
            pTxChar->notify();
            Serial.println("BLE SOS NOTIFY: " + bleMsg);
          }

          xSemaphoreGive(sosSem);

        } else if (!btnState && sosLastState) {
          sosActive    = false;
          sosLastState = false;
          Serial.println("SOS DIMATIKAN");
        }

        vTaskDelay(100 / portTICK_PERIOD_MS);
      }
    }

    void gsmTask(void *pvParameters) {
      esp_task_wdt_add(NULL);
      esp_task_wdt_reset();
      delay(5000);
      esp_task_wdt_reset();

      gsmStatus = GSM_CONNECTING;
      sendCommand("AT");
      sendCommand("AT+CPIN?");
      sendCommand("AT+CSQ");
      sendCommand("AT+CREG?");
      sendCommand("AT+CGATT?");
      initGPRS();
      gsmStatus = GSM_IDLE;

      while (1) {
        esp_task_wdt_reset();

        bool sosTrigger = (xSemaphoreTake(sosSem, 0) == pdTRUE);
        if (sosTrigger) {
          gsmStatus = GSM_CONNECTING;
          ensureGPRS();
          bool gpsFixed = gps.location.isValid();
          double lat, lng;
          portENTER_CRITICAL(&coordMux);
          lat = dangerLat;
          lng = dangerLng;
          portEXIT_CRITICAL(&coordMux);
          if (!gpsFixed) { lat = 0.0; lng = 0.0; }
          Serial.println("KIRIM SOS KE FIREBASE");
          PostToFirebase(lat, lng, gpsFixed, true);
          esp_task_wdt_reset();
          vTaskDelay(3000 / portTICK_PERIOD_MS);
          gsmStatus = GSM_IDLE;
        }

        if (currentMode == MODE_GPS) {
          unsigned long now = millis();
          bool triggered = (xSemaphoreTake(bleDisconnectSem, 0) == pdTRUE);
          if (triggered || (now - lastSendTime >= SEND_INTERVAL)) {
            lastSendTime = now;
            gsmStatus = GSM_CONNECTING;
            ensureGPRS();
            bool gpsFixed = gps.location.isValid();
            double lat, lng;
            portENTER_CRITICAL(&coordMux);
            lat = dangerLat;
            lng = dangerLng;
            portEXIT_CRITICAL(&coordMux);
            if (!gpsFixed) { lat = 0.0; lng = 0.0; }
            PostToFirebase(lat, lng, gpsFixed, false);
            esp_task_wdt_reset();
            vTaskDelay(3000 / portTICK_PERIOD_MS);
            gsmStatus = GSM_IDLE;
          }
        }

        vTaskDelay(500 / portTICK_PERIOD_MS);
      }
    }

    void setup() {
      Serial.begin(115200);
      Wire.begin(5, 6);

      if (!display.begin(I2C_ADDRESS, true)) {
        Serial.println("SH1106 tidak ditemukan!");
        while (1);
      }
      display.setContrast(255);
      display.clearDisplay();
      display.display();
      Serial.println("OLED OK");

      gpsSerial.begin(9600, SERIAL_8N1, GPS_RX, GPS_TX);
      Serial.println("GPS START");

      gsm.begin(9600, SERIAL_8N1, GSM_RX, GSM_TX);
      Serial.println("GSM START");

      pinMode(BTN_SOS, INPUT_PULLUP);
      Serial.println("SOS BUTTON READY");

      bleDisconnectSem = xSemaphoreCreateBinary();
      sosSem           = xSemaphoreCreateBinary();

      esp_task_wdt_init(WDT_TIMEOUT, true);

      BLEDevice::init("ChildTracker");
      BLEDevice::setMTU(185);
      pServer = BLEDevice::createServer();
      pServer->setCallbacks(new MyServerCallbacks());

      BLEService* pService = pServer->createService(SERVICE_UUID);
      pTxChar = pService->createCharacteristic(CHAR_TX_UUID, BLECharacteristic::PROPERTY_NOTIFY);
      pTxChar->addDescriptor(new BLE2902());
      pService->createCharacteristic(CHAR_RX_UUID, BLECharacteristic::PROPERTY_WRITE);
      pService->start();

      BLEAdvertising* pAdv = BLEDevice::getAdvertising();
      pAdv->addServiceUUID(SERVICE_UUID);
      pAdv->setScanResponse(true);
      pAdv->setMinPreferred(0x06);
      pAdv->setMinPreferred(0x12);
      pAdv->setMinInterval(32);
      pAdv->setMaxInterval(64);
      BLEDevice::startAdvertising();
      Serial.println("BLE ADVERTISING");

      xTaskCreatePinnedToCore(oledTask, "OLED", 4096, NULL, 1, NULL, 1);
      xTaskCreatePinnedToCore(gpsTask,  "GPS",  4096, NULL, 1, NULL, 0);
      xTaskCreatePinnedToCore(gsmTask,  "GSM",  8192, NULL, 1, NULL, 1);
      xTaskCreatePinnedToCore(sosTask,  "SOS",  4096, NULL, 2, NULL, 0);
    }

    void loop() {
      vTaskDelay(1000 / portTICK_PERIOD_MS);
    }