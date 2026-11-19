/// Both families are packaged with the app: offline reading never substitutes
/// the device's default Chinese sans face for the reader's serif setting.
abstract final class ReaderTypography {
  static String family(bool serif) => serif ? 'NotoSerifSC' : 'NotoSansSC';
}
