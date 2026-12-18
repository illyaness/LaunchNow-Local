import Foundation
import SwiftUI

/// The last pointer sample is an absolute position, never an animation target.
/// Only the small correction from the release point to the final grid slot interpolates.
struct DragPlacement: GeometryEffect {
    let pointer: CGPoint
    var travel: CGSize

    var animatableData: CGSize.AnimatableData {
        get { travel.animatableData }
        set { travel.animatableData = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: pointer.x + travel.width - size.width / 2,
                                              y: pointer.y + travel.height - size.height / 2))
    }
}

/// A row change in a grid normally moves the item diagonally across every column.
/// Cancel that part of the grid's interpolated position, letting a single tile
/// leave one row and enter the next at its opposite edge.
struct GridRowWrap: ViewModifier, Animatable {
    var row: CGFloat
    let rowWidth: CGFloat
    let rowHeight: CGFloat

    var animatableData: CGFloat {
        get { row }
        set { row = newValue }
    }

    private var fraction: CGFloat { row - row.rounded() }
    var correction: CGSize { CGSize(width: fraction * rowWidth, height: -fraction * rowHeight) }
    var visibility: Double {
        let t = min(1, Double(abs(fraction)) * 2)
        return 1 - t * t * (3 - 2 * t)
    }

    func body(content: Content) -> some View {
        content.offset(correction).opacity(visibility)
    }
}

// MARK: - Shared Geometry Utilities
struct GeometryUtils {
    // 两个相邻格子的间隙只有一个插入位置，与指针靠左还是靠右无关。
    // 拖动项在同一集合且位于间隙之前时，移除它会使插入位置减一。
    static func gapIndex(nearest: Int, point: CGPoint, center: CGPoint, columnWidth: CGFloat,
                         columns: Int, count: Int, source: Int?) -> Int? {
        guard columns > 1, columnWidth > 0, (0..<count).contains(nearest),
              abs(point.x - center.x) >= columnWidth / 2 else { return nil }
        let right = point.x < center.x ? nearest : nearest + 1
        guard right < count, right % columns != 0 else { return nil }
        if let source, source < right { return right - 1 }
        return right
    }

    static func cellOrigin(for index: Int,
                          containerSize: CGSize,
                          pageIndex: Int,
                          columnWidth: CGFloat,
                          appHeight: CGFloat,
                          columns: Int,
                          columnSpacing: CGFloat,
                          rowSpacing: CGFloat,
                          pageSpacing: CGFloat,
                          currentPage: Int,
                          gridPadding: CGFloat = 0,
                          scrollOffsetY: CGFloat = 0) -> CGPoint {
        let row = index / columns
        let col = index % columns
        
        let x = gridPadding + CGFloat(col) * (columnWidth + columnSpacing)
        let y = gridPadding + CGFloat(row) * (appHeight + rowSpacing) - scrollOffsetY
        
        // For multi-page layouts
        let effectivePageOffsetX = CGFloat(pageIndex - currentPage) * (containerSize.width + pageSpacing)
        
        return CGPoint(x: x + effectivePageOffsetX, y: y)
    }
    
    static func cellCenter(for index: Int,
                           containerSize: CGSize,
                           pageIndex: Int,
                           columnWidth: CGFloat,
                           appHeight: CGFloat,
                           columns: Int,
                           columnSpacing: CGFloat,
                           rowSpacing: CGFloat,
                           pageSpacing: CGFloat,
                           currentPage: Int,
                           gridPadding: CGFloat = 0,
                           scrollOffsetY: CGFloat = 0) -> CGPoint {
        let origin = cellOrigin(for: index,
                               containerSize: containerSize,
                               pageIndex: pageIndex,
                               columnWidth: columnWidth,
                               appHeight: appHeight,
                               columns: columns,
                               columnSpacing: columnSpacing,
                               rowSpacing: rowSpacing,
                               pageSpacing: pageSpacing,
                               currentPage: currentPage,
                               gridPadding: gridPadding,
                               scrollOffsetY: scrollOffsetY)
        return CGPoint(x: origin.x + columnWidth / 2, y: origin.y + appHeight / 2)
    }
    
    static func indexAt(point: CGPoint,
                        containerSize: CGSize,
                        pageIndex: Int,
                        columnWidth: CGFloat,
                        appHeight: CGFloat,
                        columns: Int,
                        columnSpacing: CGFloat,
                        rowSpacing: CGFloat,
                        pageSpacing: CGFloat,
                        currentPage: Int,
                        itemsPerPage: Int,
                        gridPadding: CGFloat = 0,
                        scrollOffsetY: CGFloat = 0,
                        pageItems: [Any]? = nil) -> Int? {
        let pageOffsetX = CGFloat(pageIndex - currentPage) * (containerSize.width + pageSpacing)
        let localX = point.x - pageOffsetX - gridPadding
        let localY = point.y - gridPadding + scrollOffsetY
        
        guard localX >= 0, localY >= 0 else { return nil }
        
        let col = Int((localX + columnSpacing / 2) / (columnWidth + columnSpacing))
        let row = Int((localY + rowSpacing / 2) / (appHeight + rowSpacing))
        
        guard col >= 0 && col < columns && row >= 0 else { return nil }
        
        let offsetInPage = row * columns + col
        guard offsetInPage >= 0 && offsetInPage < itemsPerPage else { return nil }
        
        if let pageItems = pageItems {
            guard pageItems.indices.contains(offsetInPage) else { return nil }
        }
        
        return offsetInPage
    }
}
