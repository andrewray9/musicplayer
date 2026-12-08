BUILD (Theos installed, iOS 12-capable SDK in $THEOS/sdks):
  cd JBPlayer
  python3 gen_launch.py     # only if Resources/Default-736h@3x.png is missing
  make package
  -> packages/com.example.jbplayer_1.0.0_iphoneos-arm.deb

INSTALL:
  scp packages/*.deb root@<phone-ip>:/tmp/   (default password: alpine)
  ssh root@<phone-ip> "dpkg -i /tmp/com.example.jbplayer*.deb && uicache -a"

MUSIC: put files in /var/mobile/Media/Music (also scans Downloads and Documents).
