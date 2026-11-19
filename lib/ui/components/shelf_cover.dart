import 'package:flutter/material.dart';

import '../../application/app_controller.dart';
import '../../domain/book.dart';
import 'book_cover.dart';

/// Scale the complete jacket as artwork, including the typeset fallback. The
/// shelf's real title and accessibility label remain independent of its size.
class ShelfCover extends StatelessWidget {
  const ShelfCover(
    this.book,
    this.controller,
    this.width,
    this.height, {
    super.key,
  });

  final Book book;
  final AppController controller;
  final double width, height;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    height: height,
    child: FittedBox(
      fit: BoxFit.cover,
      clipBehavior: Clip.hardEdge,
      child: MediaQuery.withNoTextScaling(
        child: BookCover(
          book: book,
          width: 120,
          height: 174,
          imageLoader: controller.loadBookCover,
          onMissingCover: controller.ensureBookCover,
        ),
      ),
    ),
  );
}
